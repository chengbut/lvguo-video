import AVFoundation
import SwiftUI
import UIKit
import WebKit
import CryptoKit
import Network

/// 网页播放容器（227 爱奇艺真视口）：226 的
/// meta viewport 路 WebKit 没吃——日记实测
/// innerWidth=750、meta=width=1280 明明在场，
/// 官方 JS 读到的仍是设备宽，桌面线等于只换
/// 了 UA。这版给 WebView 真 bounds：桌面线
/// bounds 宽恒为线路声明宽（1280）、高=容器
/// 高/scale，再用 transform 整体缩放塞回屏
/// 幕。WebKit 按 bounds 算布局视口，transform
/// 只影响呈现不影响 innerWidth，触摸坐标由
/// UIKit 随变换换算。移动线 identity、frame
/// 铺满容器，与 226 之前逐字同形态；其余平
/// 台永远移动形态，分毫不动
final class WebPlaybackContainerView: UIView {
    let webView: WKWebView
    /// 桌面线声明宽（0=移动线/其余平台）
    private(set) var desktopWidth: CGFloat = 0
    /// 正片确认后已撤缩放（229 画面嫌疑 B）：
    /// transform 缩放呈现路径从没在真机上证明
    /// 能出画，228 腾讯整集时长认了却有声黑屏。
    /// 桌面 bounds 的活儿是让官方按桌面排版、
    /// 认正片，活儿干完就回 identity 用真尺寸
    /// 呈现，不让缩放路径陪跑全集
    private(set) var presentationReleased = false

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        addSubview(webView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 切形态（主线程）：桌面给声明宽，移动给
    /// 0。容器还没尺寸时桌面线预置 1280x720
    /// bounds——首载赶在 SwiftUI 布局之前 load()
    /// 的话，页面第一拍读到的也得是桌面宽，
    /// 不能先按 0/设备宽排版再被拉宽
    func applyDesktopWidth(_ width: CGFloat) {
        desktopWidth = width
        // 换线/新载重新武装：下一条桌面线还要
        // 先吃桌面 bounds，上一条线的撤缩放不
        // 能带过来
        presentationReleased = false
        if width > 0, bounds.width <= 0 {
            webView.transform = .identity
            webView.bounds = CGRect(
                x: 0, y: 0, width: width, height: 720)
            webView.center = CGPoint(
                x: width / 2, y: 360)
        }
        setNeedsLayout()
        if bounds.width > 0 { layoutIfNeeded() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0
        else { return }
        if desktopWidth > 0, !presentationReleased {
            let scale = bounds.width / desktopWidth
            // 先撤变换再定 bounds/center：带变换设
            // frame 的结果未定义，bounds+center+
            // transform 三步分开才稳
            webView.transform = .identity
            webView.bounds = CGRect(
                x: 0, y: 0, width: desktopWidth,
                height: bounds.height / scale)
            webView.center = CGPoint(
                x: bounds.midX, y: bounds.midY)
            webView.transform = CGAffineTransform(
                scaleX: scale, y: scale)
        } else {
            webView.transform = .identity
            webView.frame = bounds
        }
    }

    /// 撤 transform 回 identity（229）：只在
    /// 桌面形态且还没撤过时真动手，返回是否真
    /// 撤了，调用方据此记日记和拍撤后探针。
    /// desktopWidth 不清——探针和形态账本还认
    /// 这条是桌面线，撤的只是呈现方式
    func releaseDesktopPresentation() -> Bool {
        guard desktopWidth > 0,
              !presentationReleased else { return false }
        presentationReleased = true
        setNeedsLayout()
        if bounds.width > 0 { layoutIfNeeded() }
        return true
    }
}

struct WebPlaybackWebView: UIViewRepresentable {
    let target: WebPlaybackTarget
    let reloadToken: Int
    var controlToken: Int = 0
    var controlCommand: String = ""
    let onLoading: (Bool) -> Void
    let onError: (String?) -> Void
    var onControlState:
        (Double, Double, Bool, Double) -> Void =
            { _, _, _, _ in }
    var onBlockedScheme: () -> Void = {}
    var onFallback: () -> Void = {}
    var onPlaying: () -> Void = {}
    var onStalled: () -> Void = {}
    /// 页内有官方报错/付费墙文案（222）：视图据此
    /// 把 25 秒重试遮罩降级成底部小出口，不盖证据
    var onOfficialError: (Bool) -> Void = { _ in }
    /// 判完正片/试看/分段的播放回报（223）：
    /// 续播跳转与 ended 自动连播吃它，控件
    /// 状态通道照旧只喂底栏数值
    var onPlaybackReport:
        (WebPlaybackReport) -> Void = { _ in }
    /// 画质探针实测 videoHeight（223）：底栏
    /// 只读显示档位，菜单没证明不摆可点钮
    var onVideoHeight: (Int) -> Void = { _ in }
    /// 裸开兜底在场（223 缝合）：协调器撤了
    /// 藏边框/锁滚动、官方页原样呈现时透出来，
    /// 视图据此不挂手势层——手势面盖上就滚
    /// 不到播放器，裸开的意义当场没了
    var onBareMode: (Bool) -> Void = { _ in }
    var closeTracker: WebPlaybackCloseTracker? = nil

    var effectiveHints: WebNativeHints? {
        target.effectiveHints
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(
            onLoading: onLoading, onError: onError)
        coordinator.onBlockedScheme = onBlockedScheme
        coordinator.onFallback = onFallback
        coordinator.onPlaying = onPlaying
        coordinator.onStalled = onStalled
        coordinator.onControlState = onControlState
        coordinator.onOfficialError = onOfficialError
        coordinator.onPlaybackReport = onPlaybackReport
        coordinator.onVideoHeight = onVideoHeight
        coordinator.onBareMode = onBareMode
        coordinator.closeTracker = closeTracker
        coordinator.target = target
        coordinator.fallbackURL = target.fallbackURL
        coordinator.route = target.route
        coordinator.needsRelogin = target.needsRelogin
        return coordinator
    }

    func makeUIView(
        context: Context
    ) -> WebPlaybackContainerView {
        // 201 优酷无声音量键无反应：网页播放从
        // 未激活音频会话（启动只配 category，
        // 激活只在原生播放器路径），直达继续播
        // 放时会话未激活、音量键无反应。进网页
        // 播放先激活 .playback 会话
        PlaybackEngine.configureAudioSession()
        let configuration = WKWebViewConfiguration()
        // 与登录页同一个模块持久化库：已登录状态
        // 直接带进播放页
        configuration.websiteDataStore =
            ModuleWebDataStore.store(for: target.moduleId)
        // 系统原生播放器体验：有 hints 的爱优腾
        // 网页播放不走页内小窗，一播即进 iOS
        // 原生全屏播放器；无 hints 旧源页内播放。
        // 截流开启/需重登必须允许 inline（181）：
        // 截流靠延迟全屏留约 10 秒窗口切原生，
        // 禁 inline 时一播就被系统全屏播放器接
        // 管，窗口与网页控件全没了；需重登页内
        // 登录也不能被全屏播放器盖住
        configuration.allowsInlineMediaPlayback =
            effectiveHints == nil
            || target.captureEnabled
            || target.needsRelogin
            // 204 优酷留页内播，222 腾讯照走：
            // 宿主底栏控件才在场，禁 inline 会被
            // 系统全屏接管（只有暂停/±10秒/进度，
            // 倍速拖进度全没有，退出来还剩黑屏和
            // 两条把手，日记 #546）。爱奇艺不在
            // 集合里，能播形态不动
            || target.usesInlineHostControls
        configuration.allowsPictureInPictureMediaPlayback =
            !target.usesInlineHostControls
        // 无感自动播放：不要求用户手势才出声出画
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // 爱奇艺脚本错误环形缓冲（227）：226 的
        // meta viewport 注入已删——日记实测
        // innerWidth=750 而 meta=width=1280 在
        // 场，WebKit 没吃，视口改走容器真 bounds
        // （WebPlaybackContainerView）。document-
        // start 最先装错误监听，官方 JS 早期抛的
        // 错才抓得住；综合探针读前 3 条，消息截
        // 断、文件名只留主机，完整地址不进缓冲。
        // 228 腾讯桌面线同装：桌面页不出正片时
        // 官方 JS 早期抛没抛错以前只有爱奇艺看得
        // 见。脚本自己按主机收口，m.v.qq.com 不
        // 装环，lite 线形态分毫不动
        if target.accountId == "iqiyi"
            || target.accountId == "tencent" {
            configuration.userContentController
                .addUserScript(WKUserScript(
                    source: Coordinator
                        .iqiyiErrorRingJS,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true))
        }
        // 210 优酷封堵最先装（injectScript之前），
        // 222 扩到 inline 平台集合（优酷+腾讯）：
        // playsinline+封全屏/PiP全frame，官方播放
        // 器自己抢全屏也抢不走宿主底栏
        if target.usesInlineHostControls {
            configuration.userContentController
                .add(context.coordinator,
                     name: "lvguoNativeHints")
            configuration.userContentController
                .addUserScript(WKUserScript(
                    source: Coordinator.inlineFullscreenBlockJS,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: false))
        }
        let hints = effectiveHints
        context.coordinator.hasNativeHints = hints != nil
        if let hints {
            // nativeHints：documentStart 注入藏边框/
            // 最高清/全屏脚本，只主框架；脚本回报考
            // 日记（去重），不回传 cookie/页面内容
            if !target.usesInlineHostControls {
                configuration.userContentController
                    .add(context.coordinator,
                         name: "lvguoNativeHints")
            }
            if let script = WebNativeHintsScript.make(
                target: target, hints: hints) {
                configuration.userContentController
                    .addUserScript(WKUserScript(
                        source: script,
                        injectionTime: .atDocumentStart,
                        forMainFrameOnly: true))
            }
            // nativeHints.injectScript（新口径）：
            // 门控在 injectScriptSource（域名/主
            // 框架/每页一次/需重登不执行），只主
            // 框架 documentStart 注入；日记只记
            // 长度不记脚本内容
            if let inject = WebNativeHintsScript
                .injectScriptSource(
                    target: target, hints: hints) {
                configuration.userContentController
                    .addUserScript(WKUserScript(
                        source: inject,
                        injectionTime: .atDocumentStart,
                        forMainFrameOnly: true))
                DiaryStore.shared.add(
                    "nativeHints injectScript已装 平台="
                        + target.accountId
                        + " 长\(hints.injectScript.count)")
            }
            // preloadUrls 只 TLS 预热不打接口；
            // sessionWarm 靠与登录共用的持久化
            // cookie 库天然满足（只注入不探活，
            // 宿主不后台校验登录态）
            // 主路线/回退原页域名一并预热（同安卓
            // 390），不只 hints 给的 origin
            var warmUrls: [String] = hints.preloadUrls
            warmUrls.append(target.url.absoluteString)
            if let fallback = target.fallbackURL {
                warmUrls.append(fallback.absoluteString)
            }
            // 229 腾讯取流/静态域一并暖 DNS+TLS
            // （只握手不打接口），页内 preconnect
            // 是另一层，两层不重复干活
            if target.accountId == "tencent" {
                warmUrls += [
                    "https://pbaccess.video.qq.com",
                    "https://ltsyz.gtimg.com",
                ]
            }
            WebPreconnect.warm(urls: warmUrls)
            // 207 三元拼接链拆变量，防 type-check 超时
            let diaryPlatform: String =
                hints.platform.isEmpty
                ? target.platform : hints.platform
            var diaryMsg: String =
                "内嵌网页原生化：" + diaryPlatform
            diaryMsg += " hints 藏\(hints.hideSelectors.count)"
            diaryMsg += "/播\(hints.playSelectors.count)"
            diaryMsg += "/清\(hints.qualityLabels.count)"
            diaryMsg += "，预连接\(hints.preloadUrls.count)"
            if hints.sessionWarmEnabled {
                diaryMsg += "，sessionWarm只注入cookie不探活"
            }
            if !target.route.isEmpty {
                diaryMsg += "，路线\(target.route)"
            }
            if target.fallbackURL != nil {
                diaryMsg += "，原页回退已备"
            }
            DiaryStore.shared.add(diaryMsg)
        }
        if target.captureEnabled {
            // 截流 hook：document-start 进每 frame
            // （含跨域 iframe，腾讯 txp/优酷播放器
            // 常在子 frame 发取流请求），赶在官方
            // JS 发请求前装好；JS 侧只进本平台域，
            // 原生桥再按账号槽位验 frame origin
            configuration.userContentController
                .add(context.coordinator,
                     name: "lvguoStream")
            configuration.userContentController
                .addUserScript(WKUserScript(
                    source: WebStreamCaptureScript.source(
                        accountId: target.accountId),
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: false))
            DiaryStore.shared.add(
                "截流已装：平台\(target.accountId)"
                    + "，验过主流切原生播放器，"
                    + "验不过留网页播放")
        }
        // 进度/开播回报（181）：无条件装每 frame，
        // 卡死看守与历史回写不依赖 hints/截流
        configuration.userContentController
            .add(context.coordinator,
                 name: "lvguoProgress")
        configuration.userContentController
            .addUserScript(WKUserScript(
                source: WebProgressScript.source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false))
        // 诊断探针（222）：官方报错/登录态观察/
        // 画质/全屏进出，每 frame 装——播放器常在
        // 子 frame，只探主框架会像自动选清那样
        // 一直没回报。只读不点击
        configuration.userContentController
            .add(context.coordinator,
                 name: "lvguoDiag")
        configuration.userContentController
            .addUserScript(WKUserScript(
                source: WebDiagnosticsScript.source(
                    hints: hints),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false))
        let webView = WKWebView(
            frame: .zero, configuration: configuration)
        // UA 与登录/模块取流一致，会话指纹不分叉；
        // deviceFingerprint UA 可达时优先（固定身份）
        webView.customUserAgent = target.effectiveUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        // 锁滚动只认 hints.lockScroll 且非需重登
        // （181）：旧版有 hints 就锁，源显式关/
        // 需重登登录页都滚不动
        if let hints, hints.lockScroll,
           !target.needsRelogin {
            webView.scrollView.isScrollEnabled = false
            webView.scrollView.bounces = false
        }
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        context.coordinator.webView = webView
        let container = WebPlaybackContainerView(
            webView: webView)
        context.coordinator.containerView = container
        context.coordinator.loadedToken = reloadToken
        // 首载走 beginInitialLoad（189）：爱优腾
        // 先等会话注入再加载 embed 认 VIP 最高清；
        // 形态在里面 load() 前定（227 真 bounds）
        context.coordinator.beginInitialLoad(
            webView, target: target)
        return container
    }

    /// 容器铺满提议尺寸（227）：纯 UIView 无内
    /// 在尺寸，明说吃满，免得 ZStack 里缩成一团
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: WebPlaybackContainerView,
        context: Context
    ) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateUIView(
        _ container: WebPlaybackContainerView,
        context: Context
    ) {
        let uiView = container.webView
        context.coordinator.target = target
        context.coordinator.onLoading = onLoading
        context.coordinator.onError = onError
        context.coordinator.onBlockedScheme = onBlockedScheme
        context.coordinator.onFallback = onFallback
        context.coordinator.onPlaying = onPlaying
        context.coordinator.onStalled = onStalled
        context.coordinator.onControlState = onControlState
        context.coordinator.onOfficialError = onOfficialError
        context.coordinator.onPlaybackReport =
            onPlaybackReport
        context.coordinator.onVideoHeight =
            onVideoHeight
        context.coordinator.onBareMode = onBareMode
        context.coordinator.closeTracker = closeTracker
        if context.coordinator.controlToken
            != controlToken {
            context.coordinator.controlToken =
                controlToken
            context.coordinator.sendControl(
                controlCommand, in: uiView)
        }
        if context.coordinator.loadedToken != reloadToken {
            context.coordinator.loadedToken = reloadToken
            if context.coordinator.bareMode {
                context.coordinator.bareMode = false
                // 视图 retry 时已同步清过，这里
                // 异步补报兜底（updateUIView 里
                // 直接写 @State 会撞视图更新期）
                let notify = onBareMode
                DispatchQueue.main.async { notify(false) }
            }
            // 刷新前停声防双声残留（181）
            context.coordinator.stopAllMedia(in: uiView)
            // 待手动回退（195）：重试/刷新直达官方
            // 页，不受回退冷却门控（冷却只拦自动
            // 打，不封死官方页）；无待回退才照常
            // 刷新当前页
            if context.coordinator
                .consumeManualFallback(uiView) {
                return
            }
            // 刷新后自动播放兜底要能重新注入，
            // 旧空白看守作废（防刷新中误判回退）
            context.coordinator.noteManualReload()
            // 刷新当前页（页内已选集/跳转不回原始
            // URL）；还没加载出 URL 才载目标地址
            if uiView.url != nil {
                uiView.reload()
            } else {
                uiView.customUserAgent =
                    target.effectiveUserAgent
                context.coordinator.applyLineShape(
                    url: target.url, route: target.route)
                uiView.load(URLRequest(url: target.url))
            }
        }
    }

    static func dismantleUIView(
        _ container: WebPlaybackContainerView,
        coordinator: Coordinator
    ) {
        let uiView = container.webView
        uiView.configuration.userContentController
            .removeScriptMessageHandler(
                forName: "lvguoNativeHints")
        uiView.configuration.userContentController
            .removeScriptMessageHandler(
                forName: "lvguoStream")
        uiView.configuration.userContentController
            .removeScriptMessageHandler(
                forName: "lvguoProgress")
        uiView.configuration.userContentController
            .removeScriptMessageHandler(
                forName: "lvguoDiag")
        // 关页补报最后进度（181）：JS pause 回报
        // 可能赶不上拆除，宿主存的最后位置兜底
        coordinator.markDismantled()
        coordinator.flushProgress()
        uiView.stopLoading()
        // 关页即停声（含跨域 iframe，181）：主
        // frame 停自己的并 postMessage 转发各
        // frame，旧版只停主 frame，iframe 播放
        // 器双声残留
        coordinator.stopAllMedia(in: uiView)
    }

    final class Coordinator: NSObject, WKNavigationDelegate,
        WKUIDelegate, WKScriptMessageHandler {
        var onLoading: (Bool) -> Void
        var onError: (String?) -> Void
        var onBlockedScheme: () -> Void = {}
        var onFallback: () -> Void = {}
        var onPlaying: () -> Void = {}
        var onStalled: () -> Void = {}
        var onControlState:
            (Double, Double, Bool, Double) -> Void =
                { _, _, _, _ in }
        var onOfficialError: (Bool) -> Void = { _ in }
        var onPlaybackReport:
            (WebPlaybackReport) -> Void = { _ in }
        var onVideoHeight: (Int) -> Void = { _ in }
        var onBareMode: (Bool) -> Void = { _ in }
        /// ended 去重（223）：主/子 frame 可能各
        /// 报一次集尾，3 秒内只认第一次，防自动
        /// 连播双触发连跳两集
        private var lastEndedAt = Date.distantPast
        var closeTracker: WebPlaybackCloseTracker?
        var controlToken = 0
        /// 真开始播（JS playing 事件）：卡死看守
        /// 与耗时日记据此判定，不拿 didFinish 冒充
        private var playingSeen = false
        private var loadStartedAt = Date()
        private var stallToken = 0
        /// 无边框主路线回退（1.0.4）：只回退一次，
        /// 回退页再失败摆错误页重试，不来回跳
        var fallbackURL: URL?
        var route: String = ""
        var needsRelogin = false
        private var fallbackTried = false
        /// 待手动回退（195）：自动回退被冷却拦下、
        /// 命中风控验证页、或 embed 加载完无视频
        /// 元素时置位——冷却只拦自动打官方页，
        /// 不封死官方页；用户点重试/刷新即直达
        /// 官方页（手动意图，不受冷却门控）。
        /// 旧版重试只 reload 当前 embed/失败页，
        /// 冷却期内永远到不了官方页
        private var pendingManualFallback = false
        /// 多线路聚合状态（198）：已试线地址集
        /// （每线只试一次串行）、裸开兜底已试
        private var triedLineURLs = Set<String>()
        private var bareRetryTried = false
        /// 切线后 hints 纠正（199）：切到某线/
        /// 回退官方页后记当前线 route，页面
        /// 重定向改址匹配不上线路表时，宿主在
        /// didCommit/didFinish 经 __lvguoSetLine
        /// 把 JS 的 route/borderless 纠到当前线；
        /// nil=仍在主线，JS 自行判定不干预
        private var hintsLineRoute: String? = nil
        private var lineSwitching = false
        /// 切线宽限（212 腾讯误报）：切线/回退
        /// load 后旧导航的中断错误晚到，
        /// lineSwitching 已同步置回 false，
        /// cancelled/帧框中断/连接中断被当真
        /// 失败摆「播放页加载失败·网络连接已
        /// 中断」，新页其实已加载。切线起 4 秒
        /// 内中断类错误不判失败，真卡住看守
        /// 16/25 秒给出口
        private var switchGraceUntil =
            Date.distantPast
        /// 主路线已首次加载完成：之后的页内导航
        /// （登录/选集/付费墙）失败不再 yank 回
        /// 原页，只有空白看守还能触发回退
        private var mainRouteFinished = false
        private var watchdogToken = 0
        /// WebContent 进程终止账本（229 重写）：
        /// 旧版只恢复一次、不保位置、日记几乎没
        /// 记，228 真机拖进度后异常退出，主人只
        /// 看见无声黑屏。现按间隔退避——两分钟内
        /// 第二次不自动重载（防终止-重载循环），
        /// 隔开的照常恢复并跳回位置
        private var terminationCount = 0
        private var lastTerminationAt: Date?
        /// 本轮起播时刻：终止日记要写本轮已播多
        /// 久，分得清起播就死还是播一阵被拖死
        private var playingSince: Date?
        /// 最近一次 seek（229）：终止时 seek 还没
        /// 确认且在 30 秒内，恢复目标认 seek 目
        /// 标不认旧位置——用户要去的是那儿
        private var lastSeekAt: Date?
        private var lastSeekTarget = 0.0
        private var lastSeekConfirmed = true
        /// 待恢复位置：自动恢复/手动刷新后正片
        /// 重新确认时消费，见 scheduleRecoverySeek
        private var pendingRecoveryPos: Double?
        private var recoverySeekScheduled = false
        /// hints 回报按事件计数（229）：旧版全事
        /// 件共用 4 条额度，playclick 先到就把
        /// 选清/撤遮挡挤出日记
        private var hintEventCounts: [String: Int] = [:]
        /// 16 秒探针账本（229）：诊断拍过没、界
        /// 面定时器装过没、拉流宽限用过没
        private var stallDiagDone = false
        private var stallInterfaceScheduled = false
        private var stallGraceUsed = false
        private var stallGraceUntil = Date.distantPast
        private var qualityProbesDone = Set<Int>()
        weak var webView: WKWebView?
        /// 真视口容器（227）：applyLineShape 在
        /// 每次 load() 前经它定桌面/移动形态
        weak var containerView: WebPlaybackContainerView?
        /// 当前是否桌面形态 + 探针令牌：切线即
        /// 推进令牌，旧线的 8/16 秒探针不许落到
        /// 新页上记账
        private var desktopShapeActive = false
        private var iqiyiProbeToken = 0
        /// 当前线本体（228）：无画面超时和桌面视
        /// 口都按线声明走，光靠线路名不够。首载/
        /// 切线/回退原页三处定线时同步写，新窗导
        /// 航不改（登录窗不该把播放线账本顶掉）
        private var currentLine: WebPlaybackLine? = nil
        /// 无画面两拍账本（228）：8 秒实况拍过没、
        /// 到点判定定时器装过没、空 video 延后到
        /// 线路超时装过没。看守兜底每 4 秒补触发，
        /// 没账本会把延后定时器装成一串
        private var noVideoInterimDone = false
        private var noVideoDecisionScheduled = false
        private var emptyTimeoutDeferScheduled = false

        /// 当前线无画面超时（秒，228）：源声明
        /// noVideoTimeoutMs（腾讯 page 线 20000），
        /// 没声明/无线表回落旧 8 秒，行为不变
        private var noVideoTimeoutSeconds: Double {
            let declared = currentLine?
                .noVideoTimeoutMs ?? 0
            let base = declared > 0
                ? Double(declared) / 1000 : 8
            // 236 试看集+官方已报 70013069：
            // 桌面线物理上出不了画面（日记 585
            // 第 10 集 video=0 干等满 30 秒），
            // 12 秒落锤切官方试看备线/摆出口；
            // 没报错照旧等满声明值，慢起播
            // （正片约 17 秒首达）不误切
            if target?.webTrialOnly == true,
               drmOfficialErrorSeen {
                return min(base, 12)
            }
            return base
        }

        /// 按地址/路线认线（228）：地址精确命中
        /// 优先；首载归一成 fallback 时地址未必
        /// 和线路表 page 线逐字相同，路线非空时
        /// 按路线认可播线（同主机优先）。路线为空
        /// （新窗）不猜，回 nil 让形态层自己收口
        private func resolveLine(
            url: URL, route: String
        ) -> WebPlaybackLine? {
            guard let target else { return nil }
            if let exact = target.lines.first(where: {
                $0.url == url
            }) { return exact }
            guard !route.isEmpty else { return nil }
            let sameRoute = target.lines.filter {
                $0.playable && $0.route == route
            }
            return sameRoute.first {
                $0.url.host?.lowercased()
                    == url.host?.lowercased()
            } ?? sameRoute.first
        }

        /// 平台日记名（228 泛化探针/视口共用）：
        /// 爱奇艺沿用 227 的行首，老日记对照不断
        private var platformDisplayName: String {
            switch target?.accountId ?? "" {
            case "iqiyi": return "爱奇艺"
            case "tencent": return "腾讯"
            case "youku": return "优酷"
            default:
                return target?.accountId ?? "网页"
            }
        }
        var loadedToken = 0
        var autoplayInjected = false
        var hasNativeHints = false
        /// 当前页实际 UA（196）：爱奇艺按线分
        /// 桌面/移动形态后，截流验流/本地播放头
        /// 必须跟当前页一致，不拿桌面指纹头去
        /// 拉移动页签出的流，反过来也一样
        private var currentUserAgent = ""
        private var blockedSchemeLogged = false
        private var hintEventsLogged = Set<String>()
        /// 截流目标与状态（179）：候选池/去重集/
        /// 网页正片进度（广告短进度不进这里）
        var target: WebPlaybackTarget?
        private var capturedCandidates:
            [CapturedStreamCandidate] = []
        /// 去重键 -> 上次验流时刻（202）：优酷
        /// 同址清单随分段推进长大，旧版一址只验
        /// 一次，196 秒短流验过后整集主流同址
        /// 再到被去重吞掉。30 秒后同键可重验
        private var captureSeen: [String: Date] = [:]
        private var captureVerifyCount = 0
        private var captureCapLogged = false
        /// 同键重验次数（202 核验）：周期重扫每
        /// 30 秒重报同址，单键封顶重验 3 次防
        /// 验流反复打官方+烧穿总封顶
        private var captureKeyVerifyCounts:
            [String: Int] = [:]
        private var capturePublished = false
        private var capturePublishToken = 0
        private var captureWebPosition = 0.0
        private var captureWebDuration = 0.0
        private var captureRejectLogged = false
        private var captureFirstAt: Date?
        /// 试看状态：页内试看标记/试看时长（秒）。
        /// 试看流绝不切本地、不写历史，继续等正
        /// 片；正片时长确认后清掉
        private var trialPageSeen = false
        private var trialWebDuration = 0.0
        private var trialLogged = false
        /// 试看久等看守令牌（197）：刷新/回退作废
        private var trialStallToken = 0
        private var trialStallScheduled = false
        /// 已拆除标记：切原生后网页页没被撤下 =
        /// 调用方没接管，超时回网页播放不黑屏
        private var dismantled = false
        /// 网页进度回写节流（181）：位置变化
        /// >=4 秒或距上次 >=10 秒才回调落历史
        private var lastProgressPos = -1.0
        private var lastProgressAt = Date.distantPast
        private var stallNotified = false
        /// 看守触发账本（202 腾讯看守沉默）：
        /// 三档看守各自记已触发，周期兜底据此
        /// 补触发漏掉的档位，不重复摆错误
        private var noVideoProbeDone = false
        private var stallErrorDone = false
        /// 空 video 候选账本（203 爱奇艺 www
        /// 页 video=1 ready=0 dur=-1 不切 lite）：
        /// 12 秒首探命中空壳只记候选，16 秒复探
        /// 仍全空才判无画面切线，慢网缓冲不误切
        private var emptyVideoCandidate = false
        private var emptyVideoProbeDone = false
        private var emptyLoadingExtended = false
        // 208 自动加载限流/裸开宽限/进度同步账本
        private var lastAutoLoadAt = Date.distantPast
        private var autoLoadTimes: [Date] = []
        private var bareAt = Date.distantPast
        var bareMode = false
        private var controlStateLogged = false
        private var progressLogged = false
        private var progressOffset = 0.0
        private var lastRawPos = -1.0
        private var lastRawDur = 0.0
        /// 诊断账本（222）：当前线路名（日记要分得
        /// 清桌面线还是 m 线报的错）、本页官方报错
        /// 去重与在场标记、登录观察每页只记一次、
        /// 探针收集箱、切线次数与最近切线原因
        private var currentLineName = ""
        private var officialErrorSeen = false
        /// 236 本页官方报错含 70013069（DRM
        /// 不支持加密播放）：试看集无画面超时
        /// 据此收紧，见 noVideoTimeoutSeconds
        private var drmOfficialErrorSeen = false
        private var loggedErrorTexts = Set<String>()
        private var loginObservationLogged = false
        /// 本页记过的登录探针状态组合（登录钮/试看
        /// 墙/头像）：每种组合记一行，轮次再多也
        /// 就几行。#558 爱奇艺一条观察没报，日记
        /// 分不清是没登录钮、没认出墙还是头像一票
        /// 否决了——这行就是来分这个的
        private var loginProbeStates = Set<String>()
        private var qualityProbeDone = false
        private var diagCounter = 0
        private var diagPending:
            [String: [[String: Any]]] = [:]
        private var switchCount = 0
        private var lastSwitchReason = ""
        private var lastFullscreenLog = ""
        private var lastFullscreenAt = Date.distantPast
        /// 同址刚切过原生又回来=原生播不好，3 分钟
        /// 内留网页兜底不循环横跳（同安卓 421）；
        /// 只存地址哈希+时刻，不存完整 URL
        private static var capturePublishedAt:
            [String: Date] = [:]

        /// 210 优酷全frame封系统接管，222 腾讯
        /// 同层共用：playsinline 盯新video+封
        /// 全屏/PiP/presentationMode。只封呈现
        /// 方式，不碰登录入口和试看限制
        static let inlineFullscreenBlockJS: String = #"""
        (function(){try{if(window.__lvguoFsBlock)return;window.__lvguoFsBlock=1;function blocked(){try{window.webkit.messageHandlers.lvguoNativeHints.postMessage({event:'fullscreen-blocked',detail:''});}catch(e){}return Promise.resolve();}
        function inline(v){try{v.setAttribute('playsinline','');v.setAttribute('webkit-playsinline','');v.playsInline=true;v.disablePictureInPicture=true;}catch(e){}}
        function scan(){try{document.querySelectorAll('video').forEach(inline);}catch(e){}}
        scan();try{var obsT=null;new MutationObserver(function(muts){try{var need=false;for(var i=0;i<muts.length&&!need;i++){var ns=muts[i].addedNodes;for(var j=0;j<ns.length;j++){var n=ns[j];if(n.tagName==='VIDEO'||(n.querySelector&&n.querySelector('video'))){need=true;break;}}}if(!need||obsT)return;obsT=setTimeout(function(){obsT=null;scan();},500);}catch(e){}}).observe(document.documentElement,{childList:true,subtree:true});}catch(e){}
        document.addEventListener('play',function(e){if(e.target&&e.target.tagName==='VIDEO')inline(e.target);},true);
        try{Element.prototype.requestFullscreen=blocked;}catch(e){}
        try{Element.prototype.webkitRequestFullscreen=blocked;}catch(e){}
        try{HTMLVideoElement.prototype.webkitEnterFullscreen=function(){blocked();};}catch(e){}
        try{HTMLVideoElement.prototype.webkitRequestFullscreen=blocked;}catch(e){}
        try{HTMLVideoElement.prototype.webkitEnterFullScreen=function(){blocked();};}catch(e){}
        try{HTMLVideoElement.prototype.webkitRequestFullScreen=blocked;}catch(e){}
        try{Element.prototype.webkitRequestFullScreen=blocked;}catch(e){}
        try{var origMode=HTMLVideoElement.prototype.webkitSetPresentationMode;HTMLVideoElement.prototype.webkitSetPresentationMode=function(m){if(m==='fullscreen'||m==='picture-in-picture'){blocked();return;}return origMode.call(this,m);};}catch(e){}
        try{if(window.HTMLVideoElement)HTMLVideoElement.prototype.requestPictureInPicture=function(){blocked();return Promise.reject(new Error('blocked'));};}catch(e){}
        }catch(e){}})();
        """#

        /// 脚本错误环形缓冲（227）：document-start
        /// 装，只记消息前 120 字 + 文件主机 + 行号，
        /// 完整地址与查询不进缓冲；资源加载失败
        /// （target 是元素）只记标签与主机。环上限
        /// 12 条，综合探针读前 3 条——早期错最有
        /// 定性价值，后面的连锁错不刷日记
        static let iqiyiErrorRingJS: String = #"""
        (function(){try{if(window.__lvguoErrRing)return;if(location.hostname==='m.v.qq.com')return;window.__lvguoErrRing=[];
        function hostOf(u){try{return new URL(u,location.href).hostname||'?';}catch(e){return '?';}}
        function push(s){try{var r=window.__lvguoErrRing;if(r.length<12)r.push(String(s).slice(0,160));}catch(e){}}
        window.addEventListener('error',function(e){try{
          if(e&&e.target&&e.target!==window&&e.target.tagName){
            push('资源失败 '+e.target.tagName+'@'+hostOf(e.target.src||e.target.href||''));return;}
          push(((e&&e.message)||'error').slice(0,120)+' @'+hostOf((e&&e.filename)||'')+':'+((e&&e.lineno)||0));
        }catch(x){}},true);
        window.addEventListener('unhandledrejection',function(e){try{
          var r=e&&e.reason;push('promise拒绝 '+String((r&&r.message)||r||'').slice(0,120));
        }catch(x){}});
        // 229 鉴权类资源取证：官方到底打没打取流/
        // 用户信息接口、状态码多少，以前全靠猜。
        // 只记主机+脱敏路径（长串换#、查询整段
        // 不记）+状态码+相对时刻，上限 20 条，
        // 桌面探针带出来。状态码读不到记?，不编
        window.__lvguoAuthRes=[];
        try{var po=new PerformanceObserver(function(list){
          list.getEntries().forEach(function(e){try{
            if(window.__lvguoAuthRes.length>=20)return;
            if(!/pbaccess|getvinfo|vinfo|userinfo|login/i.test(e.name))return;
            var u=new URL(e.name);
            var p=u.pathname.replace(/[A-Za-z0-9_\-]{16,}/g,'#').slice(0,90);
            var st=(e.responseStatus==null||e.responseStatus===0)?'?':e.responseStatus;
            window.__lvguoAuthRes.push(u.hostname+p+' '+st+'@'+Math.round(e.startTime)+'ms');
          }catch(x){}});});
          po.observe({type:'resource',buffered:true});
        }catch(x){}
        }catch(e){}})();
        """#

        /// 线路形态落地（227 真视口，228 泛化）：首载/切线/
        /// 回退原页/新窗四处 load() 前都调这一口，
        /// 不各写一份。桌面线给容器桌面宽（bounds
        /// 真声明宽 + transform 缩放），lite/m、
        /// embed、passport 等子域一律还原
        /// identity——切 lite 不
        /// 还原的话 m 页会顶着桌面宽排版，196 的半
        /// 屏空白当场回来。形态只认线路（主机+路
        /// 线），UA 在各调用点已先按线定好；源一
        /// 处桌面 UA 都没给时日记形态行会如实报
        func applyLineShape(url: URL, route: String) {
            iqiyiProbeToken += 1
            guard let target else {
                desktopShapeActive = false
                containerView?.applyDesktopWidth(0)
                return
            }
            // 228 泛化口径：爱奇艺走 227 原判据逐
            // 字不变（www page 线、声明缺失也落
            // 1280，它能播的形态不许改坏）；其余平
            // 台只认源真声明过的桌面线——page 路线
            // （新窗路线为空时认同主机当前 page 线）、
            // 线路 viewportWidth>=800、线或当前 UA
            // 是桌面串，三样齐才给真 bounds。腾讯
            // page 线（桌面 UA+1280）正中这条：以前
            // 桌面 UA 顶着手机宽，官方按窄屏排版，
            // 等于桌面线只放行一半。embed 不进（优
            // 酷 embed 能播形态不动，腾讯 embed 已
            // 排除），lite/m 站不进，声明没给不编宽
            var desktopWidth = 0
            if target.accountId == "iqiyi" {
                if WebPlaybackTarget
                    .isIqiyiDesktopPageLine(
                        route: route, url: url) {
                    desktopWidth = target
                        .iqiyiDesktopViewportWidth
                }
            } else {
                let host = url.host?.lowercased() ?? ""
                let mobileHost = host.hasPrefix("m.")
                var line = resolveLine(url: url, route: route)
                if line == nil, route.isEmpty,
                   let current = currentLine,
                   current.route == "page",
                   current.url.host?.lowercased() == host {
                    // 桌面页点出的同主机新窗还是桌面
                    // 形态，别一开窗就打回手机宽
                    line = current
                }
                if !mobileHost, route != "lite",
                   route != "embed", let line,
                   line.route == "page",
                   line.viewportWidth >= 800,
                   WebPlaybackTarget.isDesktopUserAgent(
                       line.userAgent)
                       || WebPlaybackTarget
                           .isDesktopUserAgent(
                               currentUserAgent) {
                    desktopWidth = line.viewportWidth
                }
            }
            guard desktopWidth > 0 else {
                if desktopShapeActive {
                    DiaryStore.shared.add(
                        platformDisplayName
                            + "视口：还原移动形态"
                            + "（identity，"
                            + (url.host ?? "?")
                            + " 路线="
                            + (route.isEmpty
                                ? "未声明" : route)
                            + "）")
                }
                desktopShapeActive = false
                containerView?.applyDesktopWidth(0)
                return
            }
            let width = CGFloat(desktopWidth)
            desktopShapeActive = true
            containerView?.applyDesktopWidth(width)
            let bounds = containerView?.webView.bounds
            DiaryStore.shared.add(
                platformDisplayName + "视口：桌面真 bounds"
                    + " \(Int(bounds?.width ?? width))"
                    + "x\(Int(bounds?.height ?? 720))"
                    + " + transform 缩放（线路声明宽"
                    + "\(desktopWidth)，UA形态="
                    + WebPlaybackTarget.userAgentShape(
                        currentUserAgent)
                    + "；meta 路 WebKit 没吃，布局视口"
                    + "就是声明宽）")
        }

        /// 桌面线综合探针（227）：didFinish/8 秒/
        /// 16 秒各一行，没命中也写无——旧探针只有
        /// 形态一行，桌面页真加载了却不出正片时，
        /// 分不清是播放器没挂、MediaSource 不支
        /// 持、脚本早期抛错还是登录墙被藏元素盖
        /// 住。一行带齐：title、readyState、真视
        /// 口、platform/触点、MSE 能力、video 实
        /// 况（currentSrc 只记主机）、容器命中与
        /// 文本、报错/登录钮可见与被藏两档、脚本
        /// 错误前 3 条、资源按主机计数。cookie 与
        /// 完整 URL 不进日记，页面文本过脱敏
        private static let iqiyiDesktopProbeJS: String = #"""
        (function(){try{
        var o={};
        function txt(el,n){try{return String((el&&(el.innerText||el.textContent))||'').replace(/\s+/g,' ').trim().slice(0,n||80);}catch(e){return '';}}
        function vis(el){try{var r=el.getBoundingClientRect();var s=getComputedStyle(el);
          return r.width>0&&r.height>0&&s.display!=='none'&&s.visibility!=='hidden'&&Number(s.opacity||1)>0;}catch(e){return false;}}
        function hostOf(u){try{return u?new URL(u,location.href).hostname:'无';}catch(e){return '无';}}
        o.host=location.hostname||'无';
        o.title=String(document.title||'').slice(0,80)||'无';
        o.ready=document.readyState||'无';
        o.iw=window.innerWidth||0;o.ih=window.innerHeight||0;
        o.platform=(navigator.platform||'无');
        o.touch=(navigator.maxTouchPoints==null?-1:navigator.maxTouchPoints);
        o.ms=typeof MediaSource!=='undefined'?'有':'无';
        o.mms=typeof ManagedMediaSource!=='undefined'?'有':'无';
        try{o.canplay=document.createElement('video').canPlayType('application/vnd.apple.mpegurl')||'空';}catch(e){o.canplay='无';}
        var vs=[].slice.call(document.querySelectorAll('video'));
        o.vcount=vs.length;
        var v=null,best=-1;
        vs.forEach(function(x){var r=x.getBoundingClientRect();var a=r.width*r.height;if(a>best){best=a;v=x;}});
        if(v){var r=v.getBoundingClientRect();
          o.vsrc=hostOf(v.currentSrc||v.src||'');
          o.vnet=v.networkState;o.vready=v.readyState;
          o.verr=(v.error&&v.error.code)?v.error.code:0;
          o.vrect=Math.round(r.width)+'x'+Math.round(r.height)+'@'+Math.round(r.left)+','+Math.round(r.top);
          o.vdur=(isFinite(v.duration)&&v.duration>0)?Math.round(v.duration):-1;
        }else{o.vsrc='无';o.vnet=-1;o.vready=-1;o.verr=0;o.vrect='无';o.vdur=-1;}
        var sels=__SELECTORS__;o.cont='无';o.contCount=0;o.contText='无';o.contVis='无';
        for(var i=0;i<sels.length;i++){try{
          var els=document.querySelectorAll(sels[i]);
          if(!els.length)continue;
          var pick=null;
          for(var j=0;j<els.length;j++){if(vis(els[j])){pick=els[j];break;}}
          o.cont=sels[i];o.contCount=els.length;
          o.contVis=pick?'可见':'全被藏';
          o.contText=txt(pick||els[0],80)||'无';
          break;
        }catch(e){}}
        o.errVis=0;o.errHid=0;o.loginVis=0;o.loginHid=0;
        var cands=[].slice.call(document.querySelectorAll('a,button,[role="button"],[class*="login"],[class*="Login"],[class*="error"],[class*="Error"],[class*="trial"],[class*="vip"]')).slice(0,500);
        cands.forEach(function(el){try{
          var t=txt(el,60);var c=String(el.className||'')+' '+String(el.id||'');
          var isLogin=(t.length<=24&&/登录|login/i.test(t))||/login/i.test(c);
          var isErr=/错误|失败|异常|繁忙|不存在|无法播放|试看|error/i.test(t)||/error/i.test(c);
          if(isLogin){if(vis(el))o.loginVis++;else o.loginHid++;}
          if(isErr){if(vis(el))o.errVis++;else o.errHid++;}
        }catch(e){}});
        o.scriptErrs=(window.__lvguoErrRing||[]).slice(0,3);
        o.scriptErrTotal=(window.__lvguoErrRing||[]).length;
        var counts={};
        try{performance.getEntriesByType('resource').forEach(function(e){
          var h=hostOf(e.name);counts[h]=(counts[h]||0)+1;});}catch(e){}
        var hosts=Object.keys(counts).sort(function(a,b){return counts[b]-counts[a];}).slice(0,8);
        o.perf=hosts.length?hosts.map(function(h){return h+'='+counts[h];}).join(','):'无';
        // 229 呈现现场（有声黑屏定性，去平台门控
        // 的探针两家都多记这些字段，爱奇艺判据一
        // 处不动、只是日记更全）：视口/meta/滚动、
        // video 父链 8 层逐层矩形与样式、画面中
        // 心叠了什么、video 在不在视口内。黑纸盖
        // 着、父链被藏/透明、缩放没出画，三种死法
        // 在这一行里长得完全不一样
        try{var mv=document.querySelector('meta[name="viewport"]');
          o.meta=String((mv&&mv.getAttribute('content'))||'无').slice(0,60);}catch(e){o.meta='无';}
        o.dpr=window.devicePixelRatio||0;
        o.vv=(window.visualViewport?Math.round(window.visualViewport.scale*100)/100:-1);
        o.hidden=!!document.hidden;
        o.scroll=Math.round(window.scrollX||0)+','+Math.round(window.scrollY||0);
        function sig(el){try{
          var cls=String(el.className||'').split(/\s+/).filter(Boolean).slice(0,2).join('.');
          return String(el.tagName||'?').toLowerCase()
            +(el.id?'#'+String(el.id).slice(0,24):'')
            +(cls?'.'+cls.slice(0,36):'');
        }catch(e){return '?';}}
        o.chain='无video';o.atCenter='无';o.vIn='无';
        o.vPaused='无';o.vTime=-1;
        if(v){try{
          o.vPaused=!!v.paused;
          o.vTime=Math.round(v.currentTime||0);
          var vr=v.getBoundingClientRect();
          o.vIn=(vr.right>0&&vr.bottom>0
            &&vr.left<(window.innerWidth||0)
            &&vr.top<(window.innerHeight||0))?'在':'不在';
          var layers=[],node=v;
          for(var d=0;d<9&&node;d++){
            var r2=node.getBoundingClientRect();
            var s2=getComputedStyle(node);
            layers.push(sig(node)+' '
              +Math.round(r2.width)+'x'+Math.round(r2.height)
              +'@'+Math.round(r2.left)+','+Math.round(r2.top)
              +' '+s2.position+' z='+s2.zIndex
              +' d='+s2.display+' vis='+s2.visibility
              +' op='+s2.opacity+' ov='+s2.overflow
              +' bg='+s2.backgroundColor);
            node=node.parentElement;}
          o.chain=layers.join(' < ');
          var cx=Math.min(Math.max(vr.left+vr.width/2,1),
            (window.innerWidth||2)-1);
          var cy=Math.min(Math.max(vr.top+vr.height/2,1),
            (window.innerHeight||2)-1);
          var stack=document.elementsFromPoint(cx,cy).slice(0,6);
          o.atCenter=stack.length?stack.map(function(el){
            var s3=getComputedStyle(el);
            var r3=el.getBoundingClientRect();
            return sig(el)+'(z='+s3.zIndex+' '
              +Math.round(r3.width)+'x'+Math.round(r3.height)
              +' bg='+s3.backgroundColor+')';
          }).join(' > '):'无';
        }catch(e){}}
        o.authRes=(window.__lvguoAuthRes||[]).slice(0,12).join(' | ')||'无';
        // 229 页头用户区盘点（不看可见性）：官方认
        // 没认登录，页头其实写着——藏边框把页头藏
        // 了不等于它没渲染。只记关键词在不在、头
        // 像节点数、被哪层 display:none 藏的（含
        // inline 标记），昵称不读、文本不带出来
        try{
          var scopes=[];
          ['.mod_user','[class*="user_center"]',
           '[class*="header_user"]','[class*="mod_header"]',
           'header'].forEach(function(sel){
            try{document.querySelectorAll(sel).forEach(
              function(el){if(scopes.indexOf(el)<0
                &&scopes.length<6)scopes.push(el);});
            }catch(e){}});
          if(!scopes.length)o.headerUser='无页头用户区';
          else{
            var allText=scopes.map(function(el){
              return String(el.textContent||'');}).join(' ');
            var avatars=0;
            scopes.forEach(function(el){try{
              avatars+=el.querySelectorAll(
                '[class*="avatar"],[class*="user_img"],'
                +'[class*="userImg"],img[class*="user"]').length;
            }catch(e){}});
            var hiddenBy='无';
            var walk=scopes[0];
            for(var u=0;u<8&&walk;u++){
              var ws=getComputedStyle(walk);
              if(ws.display==='none'){
                hiddenBy=sig(walk)
                  +((walk.style&&walk.style.display==='none')
                    ?'(inline)':'(样式表)');
                break;}
              walk=walk.parentElement;}
            o.headerUser='区='+scopes.map(sig).slice(0,3).join(',')
              +' 登录词='+(/登录/.test(allText)?'有':'无')
              +' 开通='+(/开通/.test(allText)?'有':'无')
              +' VIP='+(/VIP/i.test(allText)?'有':'无')
              +' 个人中心='+(/个人中心/.test(allText)?'有':'无')
              +' 头像节点='+avatars
              +' 被藏于='+hiddenBy;
          }
        }catch(e){o.headerUser='探针出错';}
        return JSON.stringify(o);
        }catch(e){return 'probeErr';}})()
        """#

        /// 228 去平台门控：谁在桌面形态谁有实况
        /// 行，容器选择器按平台——源 hints
        /// playerSelectors 恒排前，爱奇艺兜底表
        /// 逐字保留，腾讯补 txp 兜底（源声明
        /// #video_container/.txp_player 在 hints
        /// 里，hints 被门控丢掉时兜底还认得出）。
        /// completion 必达：切线前 await 回报靠它
        /// 排序，探针没回报也得放行切线不许卡死
        private func probeDesktopLine(
            _ webView: WKWebView, timing: String,
            completion: (() -> Void)? = nil
        ) {
            guard desktopShapeActive, !dismantled,
                  let target
            else {
                completion?()
                return
            }
            var selectors = target.effectiveHints?
                .playerSelectors ?? []
            switch target.accountId {
            case "tencent":
                selectors += [
                    "#video_container", ".txp_player",
                    ".mod_player_section",
                    "[class*=\"txp_player\"]",
                    "#player", "[id*=\"player\"]",
                    "[class*=\"player\"]",
                ]
            case "iqiyi":
                selectors += [
                    "#player", "#flashbox",
                    "#iqiyiPlayer", ".iqp-player",
                    "[id*=\"player\"]",
                    "[class*=\"player-wrap\"]",
                    "[class*=\"player-container\"]",
                    "[class*=\"Player\"]",
                ]
            default:
                selectors += [
                    "#player", "[id*=\"player\"]",
                    "[class*=\"player\"]",
                ]
            }
            let selectorsJSON = (try? JSONSerialization
                .data(withJSONObject: selectors))
                .flatMap { String(data: $0, encoding: .utf8) }
                ?? "[]"
            let script = Self.iqiyiDesktopProbeJS
                .replacingOccurrences(
                    of: "__SELECTORS__",
                    with: selectorsJSON)
            let lineName = lineDisplayName
            let displayName = platformDisplayName
            webView.evaluateJavaScript(script) {
                result, _ in
                guard let text = result as? String,
                      text != "probeErr",
                      let data = text.data(using: .utf8),
                      let o = (try? JSONSerialization
                        .jsonObject(with: data))
                        as? [String: Any]
                else {
                    DiaryStore.shared.add(
                        displayName
                            + "桌面探针(\(timing))："
                            + "探针没回报（页面可能已切走"
                            + "或 JS 上下文没了）")
                    completion?()
                    return
                }
                func s(_ key: String) -> String {
                    let value = o[key] as? String ?? ""
                    return value.isEmpty ? "无" : value
                }
                func n(_ key: String) -> Int {
                    (o[key] as? NSNumber)?.intValue ?? -1
                }
                let errors = (o["scriptErrs"]
                    as? [String] ?? []).map {
                    Self.sanitizedPageText($0, limit: 100)
                }
                var line: String =
                    displayName + "桌面探针(\(timing))："
                line += "线路=" + lineName
                line += " 落点=" + s("host")
                line += " title="
                    + Self.sanitizedPageText(
                        s("title"), limit: 80)
                line += " readyState=" + s("ready")
                line += " innerWidth=\(n("iw"))"
                line += " innerHeight=\(n("ih"))"
                line += " platform=" + s("platform")
                line += " maxTouchPoints=\(n("touch"))"
                line += " MediaSource=" + s("ms")
                line += " ManagedMediaSource=" + s("mms")
                line += " canPlayType(mpegurl)="
                    + s("canplay")
                line += " video=\(n("vcount"))"
                line += " currentSrc主机=" + s("vsrc")
                line += " networkState=\(n("vnet"))"
                line += " videoReady=\(n("vready"))"
                line += " error.code=\(n("verr"))"
                line += " 时长=\(n("vdur"))"
                line += " 矩形=" + s("vrect")
                line += " 容器=" + s("cont")
                line += "(\(n("contCount"))个/"
                    + s("contVis") + ")"
                line += " 容器文本="
                    + Self.sanitizedPageText(
                        s("contText"), limit: 80)
                line += " 报错可见\(n("errVis"))"
                    + "/被藏\(n("errHid"))"
                line += " 登录钮可见\(n("loginVis"))"
                    + "/被藏\(n("loginHid"))"
                line += " 脚本错误共"
                    + "\(max(0, n("scriptErrTotal")))条"
                line += errors.isEmpty
                    ? "(无)"
                    : "前\(errors.count)条="
                        + errors.joined(separator: " | ")
                line += " 资源主机=" + s("perf")
                // 229 呈现现场与登录取证，见探针 JS
                // 注释。签名在 JS 侧已截断、路径已脱
                // 敏，这里只卡长度——文案脱敏会把
                // txp_videos_container 这类正经类名
                // 当长串抹掉，探针就白探了
                line += " meta=" + s("meta")
                line += " dpr=\((o["dpr"] as? NSNumber)?.doubleValue ?? 0)"
                line += " vvScale=\((o["vv"] as? NSNumber)?.doubleValue ?? -1)"
                line += " hidden="
                    + ((o["hidden"] as? Bool ?? false)
                       ? "是" : "否")
                line += " scroll=" + s("scroll")
                line += " video在视口=" + s("vIn")
                line += " paused="
                    + ((o["vPaused"] as? Bool).map {
                        $0 ? "是" : "否"
                    } ?? "无")
                line += " currentTime=\(n("vTime"))"
                line += " 父链=["
                    + String(s("chain").prefix(900)) + "]"
                line += " atCenter=["
                    + String(s("atCenter").prefix(500)) + "]"
                line += " 页头用户区=["
                    + String(s("headerUser").prefix(300)) + "]"
                line += " authRes=["
                    + String(s("authRes").prefix(600)) + "]"
                DiaryStore.shared.add(line)
                completion?()
            }
        }

        /// 桌面线探针三拍（227）：didFinish 立刻
        /// 一行，8/16 秒各补一行——官方播放器常
        /// 晚挂载，didFinish 那拍 video=0 不算定
        /// 性。令牌防切线后旧拍落到新页
        private func scheduleDesktopLineProbes(
            _ webView: WKWebView
        ) {
            guard desktopShapeActive else { return }
            probeDesktopLine(webView, timing: "didFinish")
            let token = iqiyiProbeToken
            for seconds in [8.0, 16.0] {
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + seconds
                ) { [weak self, weak webView] in
                    guard let self, let webView,
                          token == self.iqiyiProbeToken,
                          self.desktopShapeActive,
                          !self.dismantled
                    else { return }
                    self.probeDesktopLine(
                        webView,
                        timing: "\(Int(seconds))秒")
                }
            }
        }

        /// 爱奇艺线路形态日记·拟载（日记 #558）：
        /// 每次首载/切线/回退原页/新窗加载前记一
        /// 行宿主打算用什么形态打——UA 只记桌面/
        /// 移动不记整串，视口记注入宽或设备宽。
        /// 加载根本没完成时也有这行，分得清是宿主
        /// 没放行还是官方没回
        private func logIqiyiPlannedShape(
            _ what: String, url: URL, routeText: String
        ) {
            guard let target,
                  target.accountId == "iqiyi"
            else { return }
            let userAgent = currentUserAgent.isEmpty
                ? target.effectiveUserAgent
                : currentUserAgent
            // 227：视口形态只认线路（同
            // applyLineShape），UA 形态单列一栏，
            // 两件分开报不互相遮
            let desktop = WebPlaybackTarget
                .isIqiyiDesktopPageLine(
                    route: routeText, url: url)
            var line: String = "爱奇艺线路形态(拟载)："
            line += what
            line += " 线路=" + lineDisplayName
            line += " 路线="
                + (routeText.isEmpty ? "未声明" : routeText)
            line += " 地址=" + (url.host ?? "?") + url.path
            line += " UA形态="
                + WebPlaybackTarget
                    .userAgentShape(userAgent)
            line += desktop
                ? " 视口=真bounds\(target.iqiyiDesktopViewportWidth)"
                : " 视口=设备宽(identity)"
            DiaryStore.shared.add(line)
        }

        /// 爱奇艺线路形态日记·实测：didFinish 在
        /// 页面里读真落点、navigator UA 形态和
        /// innerWidth。桌面线真加载的判据是三件
        /// 齐——落点 www、UA 桌面、innerWidth
        /// >=1000（227 真 bounds 生效时就是
        /// 1280，横竖屏都不变，meta 那栏只剩官
        /// 方自己的）；缺哪件日记直接写明，
        /// 试看再出现时不用猜是没放行、被重定向
        /// m 站还是视口没钉住
        private static let iqiyiShapeProbeJS: String = #"""
        (function(){try{var m=document.querySelector('meta[name="viewport"]');var c=((m&&m.getAttribute('content'))||'无').slice(0,60).replace(/\|/g,'/');var ua=navigator.userAgent||'';var shape=/Windows NT|Macintosh/.test(ua)?'桌面':(/iPhone|iPad|Android|Mobile/.test(ua)?'移动':'未知');return [location.hostname,(location.pathname||'').slice(0,120).replace(/\|/g,'/'),window.innerWidth||0,window.innerHeight||0,c,shape,document.querySelectorAll('video').length].join('|');}catch(e){return 'probeErr';}})()
        """#

        private func probeIqiyiLineShape(
            _ webView: WKWebView
        ) {
            guard let target,
                  target.accountId == "iqiyi"
            else { return }
            let lineName = lineDisplayName
            let routeText = route
            let declared = target.iqiyiDesktopViewportWidth
            webView.evaluateJavaScript(
                Self.iqiyiShapeProbeJS
            ) { result, _ in
                guard let text = result as? String,
                      text != "probeErr"
                else { return }
                let parts = text.split(
                    separator: "|",
                    omittingEmptySubsequences: false
                ).map(String.init)
                guard parts.count >= 7 else { return }
                let host = parts[0].lowercased()
                let innerWidth = Int(parts[2]) ?? 0
                let shape = parts[5]
                let onWww = host == "www.iqiyi.com"
                    || host == "iqiyi.com"
                let verdict: String
                if onWww, shape == "桌面",
                   innerWidth >= 1000 {
                    verdict = "是"
                } else if onWww, shape == "桌面" {
                    verdict = "UA桌面但视口没生效"
                } else if onWww {
                    verdict = "否(www但UA不是桌面)"
                } else if host == "m.iqiyi.com" {
                    verdict = "否(落m站)"
                } else {
                    verdict = "否(落点不是www)"
                }
                var line: String = "爱奇艺线路形态(实测)："
                line += "线路=" + lineName
                line += " 路线="
                    + (routeText.isEmpty
                        ? "未声明" : routeText)
                line += " 落点=" + parts[0] + parts[1]
                line += " UA形态=" + shape
                line += " innerWidth=\(innerWidth)"
                line += " innerHeight=" + parts[3]
                line += " meta=" + parts[4]
                line += " 线路声明视口=\(declared)"
                line += " video=" + parts[6]
                line += " 桌面页真加载=" + verdict
                DiaryStore.shared.add(line)
            }
        }

        /// 208 自动加载限流：连环切线/回退
        /// 拉开到4秒间隔、60秒最多2次自动
        /// 加载，裸开后6秒宽限给播放器挂载；
        /// 手动不拦。拦下置待手动+日记
        private func autoLoadAllowed(
            manual: Bool
        ) -> Bool {
            if manual { return true }
            let now = Date()
            autoLoadTimes = autoLoadTimes.filter {
                now.timeIntervalSince($0) < 60
            }
            let bareGrace = bareMode
                && now.timeIntervalSince(bareAt) < 6
            if bareGrace
                || now.timeIntervalSince(
                    lastAutoLoadAt) < 4
                || autoLoadTimes.count >= 2 {
                pendingManualFallback = true
                DiaryStore.shared.add(
                    "网页播放自动切线限流 平台="
                        + (target?.accountId ?? "")
                        + " 待手动重试")
                return false
            }
            lastAutoLoadAt = now
            autoLoadTimes.append(now)
            return true
        }

        func notePlaying() {
            guard !playingSeen else { return }
            playingSeen = true
            playingSince = Date()
            stallNotified = false
            pendingManualFallback = false
            // 真播起来清回退冷却（192）：官方已放
            // 行，后续集失败可正常回退一次
            var dict = UserDefaults.standard.dictionary(
                forKey: "webFallbackCooldown")
                as? [String: Double] ?? [:]
            if dict.removeValue(
                forKey: fallbackCooldownKey) != nil {
                UserDefaults.standard.set(
                    dict, forKey: "webFallbackCooldown")
            }
            DiaryStore.shared.add(
                "内嵌网页播放已开始："
                    + "\(route.isEmpty ? "主" : route)路线"
                    + " 耗时\(Int(Date().timeIntervalSince(loadStartedAt) * 1000))ms")
            // 222 起播后约8秒画质探针：自动选清
            // 6秒起跑，8秒时菜单/选中态/videoHeight
            // 该定型了，一行日记定性画质能不能调
            scheduleQualityProbe()
            onPlaying()
        }

        /// 时长吻合判定（181）：容差取 25% 与
        /// 120 秒较大者，片头片尾/版本差异不误
        /// 杀，错集/合集/预告时长差远超此界
        static func durationMatches(
            _ candidate: Double, reference: Double
        ) -> Bool {
            guard reference > 100 else { return true }
            return abs(candidate - reference)
                <= max(reference * 0.25, 120)
        }

        /// 试看时长上限（秒）：三家试看多在
        /// 209–360 秒，取 420 封顶。无可信预期
        /// 时长时 <=420 一律按试看嫌疑处理（不
        /// 切本地、不写历史、等正片），真短集留
        /// 网页播也不误切
        static let trialDurationCap = 420.0
        /// 无预期时可直接认正片的时长下限：试看
        /// 很少给到 15 分钟；420–900 之间要网页
        /// 正片时长佐证+延长观察才切
        static let fullDurationFloor = 900.0

        /// 可信预期时长：<=420 的预期多半是被试
        /// 看污染的历史时长（试看 209 写进历史
        /// 后又被当预期，试看与它吻合、正片反被
        /// 拒），不作参考按未知处理
        static func effectiveExpected(
            _ target: WebPlaybackTarget?
        ) -> Double {
            guard let expected = target?.expectedDuration,
                  expected > trialDurationCap
            else { return 0 }
            return expected
        }

        func markDismantled() {
            guard !dismantled else { return }
            dismantled = true
            // 关页原因（222，日记 #546 黑屏那段全程
            // 无日志）：顶栏/手势由视图先写盒子，
            // 自动切原生由截流发布写；都没写就是
            // 外部撤下（如详情页换集），照实记不猜。
            // 切线本身不关页，每次切线单独有日记，
            // 这里带次数和最近原因方便对账
            var reason = closeTracker?.reason ?? ""
            if reason.isEmpty {
                reason = capturePublished
                    ? "自动切原生" : "外部关闭(未标原因)"
            }
            var line: String = "网页播放关页：原因="
            line += reason
            line += " 平台=" + (target?.accountId ?? "")
            line += " 线路=" + lineDisplayName
            line += " 已起播=" + (playingSeen ? "是" : "否")
            line += " 切线\(switchCount)次"
            if !lastSwitchReason.isEmpty {
                line += "(最近:" + lastSwitchReason + ")"
            }
            line += " 官方报错="
                + (officialErrorSeen ? "有" : "无")
            DiaryStore.shared.add(line)
        }

        /// 候选可否切本地（试看过滤总闸，入池与
        /// 发布双查）：标记流已在桥入口拒掉，这里
        /// 查时长口径——有可信预期须吻合；无预期
        /// 短流不切、中长流须网页正片时长佐证且
        /// 页内无试看标记；与已知试看时长吻合的
        /// 一律不切。返回 false = 继续等正片
        private func publishable(
            _ candidate: CapturedStreamCandidate,
            target: WebPlaybackTarget
        ) -> Bool {
            let dur = candidate.duration
            guard dur > 100, candidate.audioPaired
            else { return false }
            // 源主流门槛（198）：低于 minMain
            // （预期 85%）的短段不切原生
            if target.minMainDuration > 420,
               dur < target.minMainDuration {
                return false
            }
            // 页内试看标记在场：与已知试看时长吻合
            // 的流任何长度都不切；中短流（<900）除非
            // 明显长于已知试看时长（正片到了）也不切
            // ——有预期时长时短集试看与预期容差内
            // 吻合旧版会抢切，试看绝不切本地
            if trialPageSeen {
                if trialWebDuration > 100,
                   Self.durationMatches(
                       dur, reference: trialWebDuration) {
                    return false
                }
                if dur < Self.fullDurationFloor,
                   !(trialWebDuration > 100
                     && dur > trialWebDuration * 1.5) {
                    return false
                }
            }
            let expected = Self.effectiveExpected(target)
            if expected > 0 {
                // 201 分段防切：预期本身 <900 多半
                // 是历史分段时长污染（源真预期整集
                // 通常 >=900），与分段流吻合也不切，
                // 留网页播全段不刷新
                if dur < Self.fullDurationFloor,
                   expected < Self.fullDurationFloor {
                    return false
                }
                return Self.durationMatches(
                    dur, reference: expected)
            }
            if dur <= Self.trialDurationCap {
                return false
            }
            if trialWebDuration > 100,
               dur < Self.fullDurationFloor,
               Self.durationMatches(
                   dur, reference: trialWebDuration) {
                return false
            }
            // 明显长于已知试看时长 = 正片到了，
            // 不再等网页时长佐证（网页还停在试
            // 看画面时正片流先到）
            if trialWebDuration > 100,
               dur > trialWebDuration * 1.5,
               dur >= Self.fullDurationFloor {
                return true
            }
            if dur >= Self.fullDurationFloor {
                return true
            }
            // 201 优酷时长几分钟：420–900 无预期
            // 不切。旧版拿网页时长互证放行，但优
            // 酷网页时长与截流时长同是分段值，同
            // 源互证必然吻合，几分钟分段被当正片
            // 切原生、播完刷新。无预期只认 >=900
            // 整集，短集留网页播不误切
            return false
        }

        /// 试看久等出口（197 爱奇艺只播一小段）：
        /// 试看开播解除 16/25 秒看守，30 秒仍无
        /// 正片时长确认记日记+唤顶栏给刷新出口，
        /// 不摆错误盖画面、不自动重载招风控。
        /// 独立调度标记：试看标记流先到置
        /// trialLogged 时定时器照样装，不顺序失效
        private func scheduleTrialStallIfNeeded() {
            // 236 官方试看集：试看播满就是预期
            // 结果，不调度 30 秒久等切线/唤顶栏
            // 误拦试看（切线还会丢已起播的试看
            // 画面）；正片若意外到了照常认正片
            if target?.webTrialOnly == true {
                if !trialStallScheduled {
                    trialStallScheduled = true
                    DiaryStore.shared.add(
                        "官方试看集试看开播：不切线"
                            + "不唤顶栏，播满官方试看"
                            + " 平台="
                            + (target?.accountId ?? ""))
                }
                return
            }
            guard !trialStallScheduled else { return }
            trialStallScheduled = true
            trialStallToken += 1
            let token = trialStallToken
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 30
            ) { [weak self] in
                guard let self,
                      token == self.trialStallToken,
                      self.captureWebDuration
                          <= Self.trialDurationCap,
                      !self.capturePublished,
                      !self.dismantled
                else { return }
                // 多线路（198）：当前线小段风险且
                // 有未试全段线，试看久等切下一线
                // （爱奇艺 lite 小段→www 全段），
                // 不干等试看播完；无可切线才唤顶栏
                // 222 切走前先抓试看/开通文案与
                // 登录态观察，试看页正是付费墙在场
                self.probeBeforeSwitchThen(
                    self.webView, timing: "试看切线前"
                ) { [weak self] in
                    guard let self, !self.dismantled
                    else { return }
                    if let webView = self.webView,
                       self.tryNextLine(
                           webView, token: "trialSegment",
                           reason: "试看小段无正片") {
                        return
                    }
                    DiaryStore.shared.add(
                        "网页试看30秒仍无正片，"
                            + "唤顶栏给刷新出口 平台="
                            + (self.target?.accountId ?? ""))
                    self.onStalled()
                }
            }
        }

        /// 网页正片进度（181）：位置允许减小
        /// （用户在网页里回拖/重播，旧版只增不
        /// 减，续播点永远钉在最远处）；时长与
        /// 预期/已知正片差太远的是广告/预告，
        /// 不进续播点也不写历史。节流后回调
        /// onWebProgress 落历史
        /// 返回本跳是否正片（223）：续播跳转/
        /// ended 连播/手势层共用这一判定，试看
        /// 与短广告为假——不连播、不跳续播
        @discardableResult
        func noteWebProgress(
            pos: Double, dur: Double, force: Bool,
            trial: Bool = false,
            historyDuration: Double = 0
        ) -> Bool {
            // 页内回报净化（181 合并核验）：inf/NaN
            // 时长旧守门放行（inf>100 且 pos<=inf），
            // 后续 Int 转换/续播点直接崩或钉死
            let rawPos = sanitizedSeconds(pos)
            let dur = sanitizedSeconds(dur)
            guard dur > 100 else { return false }
            let pos: Double = min(rawPos, dur)
            let expected = Self.effectiveExpected(target)
            // 试看过滤（不错写历史）：与可信预期
            // 差大、页内试看标记且时长不够正片、
            // 无预期时短时长（试看 209 秒旧版直接
            // 当正片写历史+当截流佐证抢切）一律
            // 只记试看时长，不进续播点/历史
            let trialSuspect: Bool
            if target?.accountId == "youku" {
                // 204 优酷定版网页播：分段时长是正片
                // 下发形态不是试看，进度必须落历史，
                // 否则关页续播永远停在进页那一刻；
                // 页内真试看标记仍走下面试看过滤
                trialSuspect = false
            } else if trial, dur < Self.fullDurationFloor {
                // 页内试看标记 + 中短时长：即使与
                // 预期容差内吻合也按试看（短集试看
                // 不写历史、不作截流佐证）
                trialSuspect = true
            } else if expected > 0 {
                trialSuspect = !Self.durationMatches(
                    dur, reference: expected)
            } else if trial {
                trialSuspect = dur < Self.fullDurationFloor
            } else {
                trialSuspect = dur <= Self.trialDurationCap
            }
            if trialSuspect {
                if trial { trialPageSeen = true }
                trialWebDuration = max(
                    trialWebDuration, dur)
                if !trialLogged {
                    trialLogged = true
                    DiaryStore.shared.add(
                        "网页试看时长\(safeSecondsInt(dur))秒"
                            + "不写历史不作截流佐证，"
                            + "等正片 平台="
                            + (target?.accountId ?? ""))
                }
                // 试看久等只认页内试看标记（198）：
                // 优酷全段播时网页时长报分段短值
                // 旧版误报试看唤顶栏；无标记短时长
                // 不调度、不误判
                if trial { scheduleTrialStallIfNeeded() }
                return false
            }
            // 正片时长确认：清试看状态，后续候选
            // 按正片口径判定
            if dur > Self.trialDurationCap {
                trialPageSeen = false
                trialWebDuration = 0
            }
            // 页内换集嫌疑（181）：时长大变且位置
            // 回到开头，清截流池按新集重新截，
            // 旧集候选不许切到新集画面上
            if captureWebDuration > 100,
               !Self.durationMatches(
                   dur, reference: captureWebDuration),
               pos < 15, !capturePublished {
                capturedCandidates = []
                captureSeen = [:]
                captureVerifyCount = 0
                captureCapLogged = false
                captureKeyVerifyCounts = [:]
                captureFirstAt = nil
                capturePublishToken += 1
            }
            captureWebPosition = pos
            captureWebDuration = historyDuration > 0
                ? historyDuration : dur
            // 正片已确认：没接历史回写/被节流
            // 都照样报正片，判定与回写是两件事
            guard let target,
                  let onWebProgress = target.onWebProgress
            else { return true }
            let now = Date()
            guard force
                    || abs(pos - lastProgressPos) >= 4
                    || now.timeIntervalSince(
                        lastProgressAt) >= 10
            else { return true }
            lastProgressPos = pos
            lastProgressAt = now
            if !progressLogged {
                progressLogged = true
                var msg: String = "网页进度接本地 平台="
                msg += target.accountId
                msg += " pos=\(safeSecondsInt(pos))"
                DiaryStore.shared.add(msg)
            }
            onWebProgress(
                pos,
                historyDuration > 0
                    ? historyDuration : dur)
            return true
        }

        /// 关页补报最后已知进度（181）
        func flushProgress() {
            // captureWebDuration 只存过试看过滤的
            // 正片时长；再卡一道上限，试看进度
            // 关页也不补写历史
            guard captureWebDuration > 100,
                  captureWebDuration
                    > Self.trialDurationCap
                    || target?.accountId == "youku",
                  captureWebPosition > 0,
                  let onWebProgress = target?.onWebProgress
            else { return }
            onWebProgress(
                captureWebPosition, captureWebDuration)
        }

        /// 停全部媒体含跨域 iframe（181）：主
        /// frame 自停 + postMessage 转发，hook/
        /// 进度脚本在各 frame 收到即停并再转发
        func stopAllMedia(in webView: WKWebView) {
            webView.evaluateJavaScript(
                #"""
                document.querySelectorAll('video,audio').forEach(function(v){try{v.pause();v.muted=true;}catch(e){}});document.querySelectorAll('iframe').forEach(function(fr){try{fr.contentWindow.postMessage('lvguoStopMedia','*');}catch(e){}});
                """#,
                completionHandler: nil)
        }

        /// 宿主控件命令（203）：主 frame 自发 +
        /// 转发各 iframe，进度脚本在有正片
        /// video 的 frame 执行（暂停/快进退/
        /// 拖进度/倍速），短广告不接管
        func sendControl(
            _ command: String, in webView: WKWebView
        ) {
            guard !command.isEmpty,
                  command.allSatisfy({
                      $0.isLetter || $0.isNumber
                          || $0 == ":" || $0 == "-"
                          || $0 == "."
                  })
            else { return }
            DiaryStore.shared.add(
                "网页播放控件命令 \(command) 平台="
                    + (target?.accountId ?? ""))
            // 只发主 frame（203 核验 P0）：主
            // frame 无正片 video 时进度脚本自己
            // 转发子 frame；宿主再直发 iframe 会
            // 双发，toggle 自我抵消、seek 变双倍
            webView.evaluateJavaScript(
                "window.postMessage('lvguoCtl:"
                    + command + "','*');"
            ) { _, error in
                if let error {
                    DiaryStore.shared.add(
                        "网页播放控件命令失败 "
                            + command + " "
                            + error.localizedDescription)
                }
            }
        }

        /// nativeHints 脚本回报：只记事件名+短详情，
        /// 同事件去重不刷屏；页面可伪造，故详情截断
        /// 且不据此做任何动作
        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            if message.name == "lvguoStream" {
                handleStreamMessage(message)
                return
            }
            if message.name == "lvguoDiag" {
                handleDiagMessage(message)
                return
            }
            if message.name == "lvguoProgress" {
                guard let body = message.body
                        as? [String: Any] else { return }
                let event = body["event"] as? String ?? ""
                let pos = (body["pos"] as? NSNumber)?
                    .doubleValue ?? 0
                let rawDur = (body["dur"] as? NSNumber)?
                    .doubleValue ?? 0
                let seekEnd = (body["seekEnd"]
                    as? NSNumber)?.doubleValue ?? 0
                // 208 优酷进度同步：seekable整集
                // 优先；分段下发时位置回落=新段，
                // 累计段偏移，历史进度只前进
                var dur = rawDur
                if seekEnd > dur, seekEnd <= 6 * 3600 {
                    dur = seekEnd
                }
                var effPos = pos
                var segmentMode = false
                if target?.accountId == "youku",
                   rawDur > 60, rawDur <= 420,
                   seekEnd <= rawDur + 5 {
                    segmentMode = true
                    // 只认段尾回落近0为新段，
                    // 回拖/ctlAck不误判累加
                    if event != "ctlAck", pos < 10,
                       lastRawDur > 60,
                       lastRawPos > lastRawDur - 30 {
                        progressOffset += lastRawDur
                    }
                    effPos = progressOffset + pos
                }
                if rawDur > 60 {
                    lastRawPos = pos
                    lastRawDur = rawDur
                }
                if event == "ctlAck" {
                    // 229 回执带 pos：命令发了不等于
                    // 位置动了，日记要看得见落点
                    DiaryStore.shared.add(
                        "网页播放控件回执 "
                            + ((body["cmd"] as? String)
                               ?? "")
                            + " pos=\(safeSecondsInt(pos))"
                            + " 平台="
                            + (target?.accountId ?? ""))
                }
                // 229 seek 现场：开始/落定/8 秒没确
                // 认各一行，协调器记最近一跳——进程
                // 终止时恢复目标和日记都吃这个账本
                if event == "seekStart"
                    || event == "seekDone"
                    || event == "seekStall" {
                    let seekTarget = (body["target"]
                        as? NSNumber)?.doubleValue ?? 0
                    let ready = (body["ready"]
                        as? NSNumber)?.intValue ?? -1
                    let buffered = String(
                        (body["buffered"] as? String
                         ?? "无").filter {
                            $0.isNumber || "-,无".contains($0)
                        }.prefix(120))
                    if event == "seekStart" {
                        lastSeekAt = Date()
                        lastSeekTarget = seekTarget
                        lastSeekConfirmed = false
                    } else {
                        lastSeekConfirmed =
                            event == "seekDone"
                    }
                    DiaryStore.shared.add(
                        "网页seek \(event)"
                            + " pos=\(safeSecondsInt(pos))"
                            + " target=\(safeSecondsInt(seekTarget))"
                            + " ready=\(ready)"
                            + " buffered=[\(buffered)]"
                            + " 平台="
                            + (target?.accountId ?? ""))
                }
                if event == "playing" {
                    notePlaying()
                }
                // 控件状态回报（203）：不走试看过滤
                // ——优酷分段时长 196 秒在 noteWeb
                // Progress 被判试看早退，底栏拿不到
                // 位置/时长就永远不显示。但短广告
                // （<=60 秒，控件不接管同口径）不
                // 回报，数值净化防页面灌超大值崩
                // formatWebTime（核验 P1/P2）
                if dur > 60, dur.isFinite,
                   dur <= 6 * 3600 {
                    if !controlStateLogged {
                        controlStateLogged = true
                        var msg: String =
                            "网页播放控件状态首达 平台="
                        msg += target?.accountId ?? ""
                        msg += " dur=\(Int(dur))"
                        DiaryStore.shared.add(msg)
                    }
                    let ctlPos = segmentMode ? pos : effPos
                    let ctlDur = segmentMode ? rawDur : dur
                    let safePos = ctlPos.isFinite
                        ? min(max(ctlPos, 0), ctlDur) : 0
                    let rawRate = (body["rate"]
                        as? NSNumber)?.doubleValue ?? 1
                    onControlState(
                        safePos, ctlDur,
                        (body["paused"] as? Bool)
                            ?? (event == "pause"),
                        rawRate.isFinite
                            && rawRate >= 0.25
                            && rawRate <= 4
                            ? rawRate : 1)
                }
                let expectedDur = Self
                    .effectiveExpected(target)
                let historyDur: Double = segmentMode
                    ? (expectedDur > 420
                       ? expectedDur
                       : progressOffset + rawDur)
                    : 0
                let trialFlag: Bool =
                    (body["trial"] as? Bool) ?? false
                let isMain: Bool = noteWebProgress(
                    pos: effPos,
                    dur: historyDur > 0
                        ? historyDur : dur,
                    force: event == "pause"
                        || event == "ended",
                    trial: trialFlag,
                    historyDuration: historyDur)
                // 229 正片确认后撤缩放（只腾讯桌面
                // 线）：桌面 bounds 已让官方认了正片，
                // 呈现回 identity 真尺寸，不让从没证
                // 明能出画的 transform 路径陪跑。
                // desktopShapeActive 不清，探针和形
                // 态账本还认这条线；撤后 2 秒拍一拍，
                // atCenter/父链和撤前对照
                if isMain,
                   target?.accountId == "tencent",
                   desktopShapeActive,
                   containerView?
                       .releaseDesktopPresentation()
                       == true {
                    DiaryStore.shared.add(
                        "腾讯视口：正片已确认（时长"
                            + "\(safeSecondsInt(dur))秒），"
                            + "撤 transform 缩放回"
                            + " identity 真尺寸呈现，"
                            + "桌面线账本保留")
                    if let webView {
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 2
                        ) { [weak self, weak webView] in
                            guard let self, let webView,
                                  !self.dismantled
                            else { return }
                            self.probeDesktopLine(
                                webView,
                                timing: "撤缩放后2秒")
                        }
                    }
                }
                if isMain, !segmentMode, dur > 100 {
                    scheduleRecoverySeekIfNeeded(
                        dur: dur)
                }
                // 判完再报视图（223）：ended 多
                // frame 双报在这里去重，视图只收
                // 一次集尾；pos/dur 用控件口径
                // （分段=本段，整集=整集）
                var reportEvent = event
                if event == "ended" {
                    if Date().timeIntervalSince(
                        lastEndedAt) < 3 {
                        reportEvent = "ended-duplicate"
                    } else {
                        lastEndedAt = Date()
                    }
                }
                if dur > 60, dur.isFinite,
                   dur <= 6 * 3600 {
                    onPlaybackReport(WebPlaybackReport(
                        event: reportEvent,
                        pos: segmentMode ? pos : effPos,
                        dur: segmentMode ? rawDur : dur,
                        isMainContent: isMain,
                        trial: trialFlag,
                        segmentMode: segmentMode))
                }
                return
            }
            guard message.name == "lvguoNativeHints",
                  let body = message.body as? [String: Any]
            else { return }
            let event = String(
                (body["event"] as? String ?? "")
                    .prefix(24))
            // 229 详情长度按事件：撤遮挡签名+z+尺
            // 寸要 90，选清结果要 200，起播计时一
            // 行 900，其余老口径 40
            let detailLimit: Int
            switch event {
            case "reveal": detailLimit = 90
            case "quality": detailLimit = 200
            case "boottiming": detailLimit = 900
            default: detailLimit = 40
            }
            let detail = String(
                (body["detail"] as? String ?? "")
                    .prefix(detailLimit))
            if event == "playing" {
                notePlaying()
                return
            }
            // playclick（197）：自动播到底点了播放
            // 钮还是中央进日记，腾讯不播时分得清
            // 是没点、点了没反应还是选择器全 miss
            guard event == "quality"
                    || event == "fullscreen"
                    || event == "fullscreen-blocked"
                    || event == "playclick"
                    || event == "reveal"
                    || event == "boottiming"
            else { return }
            // 229 按事件分别计数：撤遮挡单独 6 条
            // （黑纸可能不止一张），选清 12 条够从
            // 高试到低，计时 1 条，其余 4 条。旧版
            // 共用 4 条，playclick 先到就把选清挤掉
            let quota: Int
            switch event {
            case "reveal": quota = 6
            case "quality": quota = 12
            case "boottiming": quota = 1
            default: quota = 4
            }
            let key = event + "|" + detail
            guard (hintEventCounts[event] ?? 0) < quota,
                  hintEventsLogged.insert(key).inserted
            else { return }
            hintEventCounts[event, default: 0] += 1
            DiaryStore.shared.add(
                "内嵌网页原生化回报：\(event)"
                    + (detail.isEmpty ? "" : " \(detail)"))
        }


        /// 刷新/回退原页清截流池：新页主流与旧页
        /// 同址时不被旧去重集吞掉永不进原生
        private func resetCapture() {
            capturePublishToken += 1
            capturedCandidates = []
            captureSeen = [:]
            captureVerifyCount = 0
            captureCapLogged = false
            captureKeyVerifyCounts = [:]
            captureFirstAt = nil
            captureRejectLogged = false
            // 发布标记一并清（旧版不清：切过原生
            // 又回网页/刷新后截流永久关闭）；试看
            // 状态按新页重新判定
            capturePublished = false
            trialPageSeen = false
            trialWebDuration = 0
            trialLogged = false
            trialStallToken += 1
            trialStallScheduled = false
            // 网页进度不清（181）：刷新/回退原页
            // 还是同一集，清掉后截流续播点退回
            // 历史旧点；换集由 noteWebProgress
            // 时长大变判定清池
        }

        /// 截流桥入口：origin 双收窄（frame 安全源
        /// + 页内 base 均须三家域）、流地址白名单
        /// （https/非广告域/分类器认的清单或 mp4/
        /// 无广告路径）、清单限长，防任意 frame
        /// 伪造 stream 事件灌假流
        private func handleStreamMessage(
            _ message: WKScriptMessage
        ) {
            guard let target, target.captureEnabled,
                  !capturePublished,
                  let body = message.body as? [String: Any]
            else { return }
            let frameHost = message.frameInfo.request.url?
                .host
                ?? message.frameInfo.securityOrigin.host
            // origin 按当前平台收窄（cookie/截流
            // 隔离）：别家 frame/base 一律不认，
            // 旧版三家域全放行可串台截流
            guard WebStreamCapture.hostInScope(
                      frameHost,
                      accountId: target.accountId),
                  let base = body["base"] as? String,
                  WebStreamCapture.hostInScope(
                      URL(string: base)?.host,
                      accountId: target.accountId)
            else { return }
            let pos = (body["pos"] as? NSNumber)?
                .doubleValue ?? 0
            let dur = (body["dur"] as? NSNumber)?
                .doubleValue ?? 0
            // 进度统一走 noteWebProgress（181）：
            // 允许回拖减小、预期时长过滤、回写
            // 历史；旧版只增不减钉死最远点。试看
            // 标记一并传，试看进度不写历史
            noteWebProgress(
                pos: pos, dur: dur, force: false,
                trial: (body["trial"] as? Bool) ?? false)
            if (body["event"] as? String) == "time" {
                return
            }
            let rawURL = body["url"] as? String ?? ""
            let playlist = body["playlist"] as? String ?? ""
            guard playlist.count <= 700_000 else { return }
            var streamURL: URL?
            if !rawURL.isEmpty {
                guard rawURL.count < 4096,
                      let url = URL(string: rawURL),
                      url.scheme?.lowercased() == "https",
                      let host = url.host,
                      !WebStreamCapture.isAdHost(host),
                      // DASH 不入候选（181，系统核不播）
                      WebStreamCapture.kind(for: url) != nil,
                      WebStreamCapture.kind(for: url) != .dash
                else { return }
                let lower = rawURL.lowercased()
                guard !lower.contains("/ad/"),
                      !lower.contains("/ads/"),
                      !lower.contains("advert")
                else { return }
                streamURL = url
            }
            guard streamURL != nil
                    || playlist.contains("#EXTM3U")
            else { return }
            // 试看标记流绝不切本地：不入池、不验
            // 流发请求（防风控），继续等正片流；
            // 同址去重不占位，正片换址照常进来
            if WebStreamCapture.hasTrialMarker(
                url: streamURL, playlist: playlist) {
                trialPageSeen = true
                if !trialLogged {
                    trialLogged = true
                    DiaryStore.shared.add(
                        "截流命中试看标记流，不切本地"
                            + "等正片 平台="
                            + target.accountId)
                }
                return
            }
            // 去重键带清单内容哈希（181）：同长
            // 不同档/不同集清单不互吞
            let playlistHash = playlist.isEmpty ? ""
                : SHA256.hash(data: Data(playlist.utf8))
                    .prefix(8)
                    .map { String(format: "%02x", $0) }
                    .joined()
            let key = rawURL + "|" + playlistHash
            // 202 去重重验+上限：同键 30 秒内不重
            // 验（防验流刷官方），过后可重验同址
            // 长大的清单；总验流封顶 160 次防分段
            // 清单灌爆，触顶记日记不静默吞主流
            let now = Date()
            if let last = captureSeen[key],
               now.timeIntervalSince(last) < 30 {
                return
            }
            if (captureKeyVerifyCounts[key] ?? 0) >= 3 {
                return
            }
            guard captureVerifyCount < 160 else {
                if !captureCapLogged {
                    captureCapLogged = true
                    DiaryStore.shared.add(
                        "截流验流触顶160次，留网页播放"
                            + " 平台=" + target.accountId)
                }
                return
            }
            captureSeen[key] = now
            captureVerifyCount += 1
            captureKeyVerifyCounts[key] =
                (captureKeyVerifyCounts[key] ?? 0) + 1
            if let streamURL,
               let at = Self.capturePublishedAt[
                   Self.captureHash(streamURL)],
               Date().timeIntervalSince(at) < 180 {
                if !captureRejectLogged {
                    captureRejectLogged = true
                    DiaryStore.shared.add(
                        "截流暂缓：同址刚切过原生，"
                            + "留网页播放防横跳 平台="
                            + target.accountId)
                }
                return
            }
            let referer = webView?.url ?? target.url
            // 验流/本地播放请求头 UA 与网页同一
            // 指纹 UA，会话指纹不分叉
            let userAgent = currentUserAgent.isEmpty
                ? target.effectiveUserAgent
                : currentUserAgent
            let moduleId = target.moduleId
            Task { [weak self] in
                var headers = [
                    "Referer": referer.absoluteString,
                    "User-Agent": userAgent,
                ]
                // Cookie 只带给流域名本身（cookie
                // 隔离）：内嵌清单无流域名时不带——
                // 旧版按 referer 取 cookie 塞进清单
                // 变体头，引擎拉分片时把会话发给任
                // 意 CDN 域。清单靠签名分片播
                if let streamURL {
                    let cookie = await WebStreamCapture
                        .cookieHeader(
                            moduleId: moduleId,
                            url: streamURL,
                            accountId: target.accountId,
                            cookieDomains:
                                target.cookieDomains)
                    if !cookie.isEmpty {
                        headers["Cookie"] = cookie
                    }
                }
                let candidate = await WebStreamVerifier
                    .verify(
                        url: streamURL,
                        playlistText: playlist,
                        headers: headers,
                        referer: referer)
                await MainActor.run { [weak self] in
                    self?.acceptCaptured(
                        candidate, target: target)
                }
            }
        }

        /// 验流结果入池：验不过（贴片/分片/未知
        /// 时长）只记一条状态日记留网页；与网页
        /// 正片时长差超 20% 拒（截到别的视频）
        private func acceptCaptured(
            _ candidate: CapturedStreamCandidate?,
            target: WebPlaybackTarget
        ) {
            guard !capturePublished else { return }
            guard let candidate else {
                if !captureRejectLogged {
                    captureRejectLogged = true
                    DiaryStore.shared.add(
                        "截流候选验不过（贴片/分片/"
                            + "未知时长），留网页播放 平台="
                            + target.accountId)
                }
                return
            }
            // 预期时长判定（181）：计划/历史/文案
            // 给的本集时长与流差太远 = 认错正片
            // （合集/下一集预加载/长预告/试看），
            // 拒；旧版只看 >100 秒，长视频全放行。
            // 预期 <=420 视为被试看污染的历史不
            // 作参考（effectiveExpected）
            let expected = Self.effectiveExpected(target)
            if expected > 0,
               !Self.durationMatches(
                   candidate.duration,
                   reference: expected) {
                if !trialLogged {
                    trialLogged = true
                    DiaryStore.shared.add(
                        "截流时长与预期不吻合 流="
                            + "\(safeSecondsInt(candidate.duration))秒"
                            + " 预期="
                            + "\(safeSecondsInt(expected))秒"
                            + "，不切本地等正片")
                }
                return
            }
            // 无可信预期时短流按试看拒（试看 209
            // 秒旧版与网页试看时长互证抢切本地，
            // 进本地后播完试看就卡死无下一集）
            if expected == 0,
               candidate.duration
                   <= Self.trialDurationCap {
                if !trialLogged {
                    trialLogged = true
                    DiaryStore.shared.add(
                        "截流短流\(safeSecondsInt(candidate.duration))秒"
                            + "无预期时长佐证，按试看"
                            + "不切本地等正片 平台="
                            + target.accountId)
                }
                return
            }
            // 与已知试看时长吻合任何长度不入池
            // （长试看 >900 旧版入池后发布总闸
            // dur>=900 直接放行抢切）
            if trialWebDuration > 100,
               Self.durationMatches(
                   candidate.duration,
                   reference: trialWebDuration) {
                return
            }
            // 网页正片时长不吻合拒（截到别的视
            // 频）；但流明显长于网页时长时网页
            // 多半是未标记的长试看，正片流不许
            // 被它反杀，降级网页时长为试看记录
            if captureWebDuration
                   > Self.trialDurationCap,
               !Self.durationMatches(
                   candidate.duration,
                   reference: captureWebDuration) {
                if candidate.duration
                    > captureWebDuration * 1.4 {
                    trialWebDuration = max(
                        trialWebDuration,
                        captureWebDuration)
                    captureWebDuration = 0
                    captureWebPosition = 0
                } else {
                    if !captureRejectLogged {
                        captureRejectLogged = true
                        DiaryStore.shared.add(
                            "截流时长不吻合 流="
                                + "\(safeSecondsInt(candidate.duration))秒"
                                + " 网页="
                                + "\(safeSecondsInt(captureWebDuration))秒"
                                + "，留网页播放")
                    }
                    return
                }
            }
            let duplicate = capturedCandidates.contains {
                $0.variant.url == candidate.variant.url
                    && $0.variant.playlistText
                        == candidate.variant.playlistText
            }
            guard !duplicate else { return }
            if captureFirstAt == nil {
                captureFirstAt = Date()
            }
            capturedCandidates.append(candidate)
            DiaryStore.shared.add(
                "截流候选验过 平台=" + target.accountId
                    + " 类型="
                    + (candidate.isManifest
                       ? "清单" : "MP4")
                    + " 时长=\(safeSecondsInt(candidate.duration))秒"
                    + " 画质=\(candidate.variant.quality)P"
                    + " 池=\(capturedCandidates.count)")
            scheduleCapturePublish(target: target)
        }

        /// 发布窗口（181）：首候选起等最高档到
        /// 齐——旧版固定 2.5 秒且新候选重置，低
        /// 档先到高档晚到常抢切低档、候选 trickle
        /// 又无限拖。现首等 4 秒、新候选重置但
        /// 总等待封顶 8 秒；已拿到 >=1080 清单
        /// 只等 1.5 秒不干等
        private func scheduleCapturePublish(
            target: WebPlaybackTarget
        ) {
            capturePublishToken += 1
            let token = capturePublishToken
            let elapsed = captureFirstAt.map {
                Date().timeIntervalSince($0)
            } ?? 0
            let hasHigh = capturedCandidates.contains {
                $0.isManifest && $0.variant.quality >= 1080
            }
            var delay = hasHigh
                ? min(1.5, max(0.3, 8 - elapsed))
                : min(4.0, max(0.3, 8 - elapsed))
            // 无可信预期且池里只有中长流（420–
            // 900）：延长观察到首候选后 15 秒，
            // 给正片流/网页正片时长确认留窗口，
            // 防试看后段/长试看抢切；发布时再过
            // publishable 总闸
            if Self.effectiveExpected(target) == 0,
               !capturedCandidates.contains(where: {
                   $0.duration >= Self.fullDurationFloor
               }) {
                delay = max(delay, 15 - elapsed)
            }
            DispatchQueue.main.asyncAfter(
                deadline: .now() + delay
            ) { [weak self] in
                guard let self,
                      token == self.capturePublishToken
                else { return }
                self.publishCaptured(target: target)
            }
        }

        /// 切原生播放器：清单池优先于 mp4（分片
        /// 嫌疑）、默认最高画质、续播点网页正片
        /// 进度优先无则历史进度；选核走 PlayerPage
        /// 既有自动链（系统优先、内置兜底）
        private func publishCaptured(
            target: WebPlaybackTarget
        ) {
            // 210 优酷彻底关截流切系统（双保险）
            guard target.accountId != "youku",
                  !capturePublished,
                  let onCaptured = target.onCaptured
            else { return }
            // 发布再过试看总闸（入池后试看标记/
            // 网页时长可能才到）：不过闸的不切，
            // 池里留着等正片/佐证，不误切不错杀
            var pool = capturedCandidates.filter {
                publishable($0, target: target)
            }
            if pool.contains(where: { $0.isManifest }) {
                pool = pool.filter { $0.isManifest }
            }
            // 同桶比码率再比高度（181）
            pool.sort {
                if $0.variant.quality
                    != $1.variant.quality {
                    return $0.variant.quality
                        > $1.variant.quality
                }
                if $0.bandwidth != $1.bandwidth {
                    return $0.bandwidth > $1.bandwidth
                }
                return $0.height > $1.height
            }
            // 同画质只留最高码率一条进清晰度菜单，
            // 其余地址并入备用线路（181）：旧版
            // 同档多条并列，菜单重复且恢复链乱切
            var deduped: [CapturedStreamCandidate] = []
            for candidate in pool {
                if let index = deduped.firstIndex(
                    where: {
                        $0.variant.quality
                            == candidate.variant.quality
                    }) {
                    if candidate.audioPaired,
                       deduped[index].audioPaired,
                       candidate.variant.playlistText == nil,
                       deduped[index].variant.playlistText == nil,
                       let url = candidate.variant.url,
                       url != deduped[index].variant.url,
                       !deduped[index].variant.backupUrls
                           .contains(url) {
                        deduped[index].variant.backupUrls
                            .append(url)
                    }
                } else {
                    deduped.append(candidate)
                }
            }
            pool = deduped
            guard let best = pool.first,
                  best.variant.url != nil
                      || !(best.variant.playlistText
                          ?? "").isEmpty
            else {
                // 候选都在等佐证/正片：60 秒内每
                // 5 秒复查一次（网页正片时长确认
                // 后即可切），超时留网页播放不横跳
                if !capturedCandidates.isEmpty,
                   let firstAt = captureFirstAt,
                   Date().timeIntervalSince(firstAt)
                       < 60 {
                    capturePublishToken += 1
                    let token = capturePublishToken
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + 5
                    ) { [weak self] in
                        guard let self,
                              token
                                  == self.capturePublishToken,
                              !self.capturePublished
                        else { return }
                        self.publishCaptured(
                            target: target)
                    }
                }
                return
            }
            capturePublished = true
            closeTracker?.note("自动切原生")
            // 续播点净化（181 合并核验）：>1 秒才
            // 续播（片头零点不跳），非有限/超时长
            // 一律归 0 从头，不把 inf/NaN 交引擎
            let webPos = sanitizedSeconds(captureWebPosition)
            let webDur = sanitizedSeconds(captureWebDuration)
            let histStart = sanitizedSeconds(target.historyStart)
            let bestDur = sanitizedSeconds(best.duration)
            let start: Double
            if webDur > 100, webPos > 1,
               webPos < min(webDur, bestDur) - 5 {
                start = webPos
            } else if histStart > 1,
                      histStart < bestDur - 5 {
                start = histStart
            } else {
                start = 0
            }
            let request = PlaybackRequest(
                url: best.variant.url,
                playlistText: best.variant.playlistText,
                headers: best.variant.headers,
                title: target.title,
                startPosition: start,
                variants: pool.map(\.variant),
                quality: best.variant.quality,
                sourceId: target.moduleId,
                // 内核记忆分平台（181 合并核验）：
                // 三平台共用模块 id，不填 platformId
                // 腾讯播成功的内核会被爱奇艺/优酷套用
                platformId: target.accountId,
                expectedDuration: bestDur
            ).applyingHost403Preference(
                logContext: "截流起播")
            for candidate in pool {
                if let url = candidate.variant.url {
                    Self.capturePublishedAt[
                        Self.captureHash(url)] = Date()
                }
            }
            DiaryStore.shared.add(
                "截流切原生播放器 平台=" + target.accountId
                    + " 画质=\(best.variant.quality)P"
                    + " 变体=\(pool.count)"
                    + " 续播=\(safeSecondsInt(start))秒"
                    + " 系统核优先内置其次")
            // 网页视频停声让位（含 iframe，181），
            // 原生页接管画面不双声
            if let webView {
                stopAllMedia(in: webView)
            }
            onCaptured(request)
            // 失败回网页：调用方正常接管会先撤下
            // 网页页（dismantle）；6 秒后网页页还
            // 在 = 原生页没接上（呈现被守卫吞掉
            // 等），恢复网页播放并重开截流，不留
            // 停声黑屏。选集/连播由调用方 session
            // 承接（详情/历史 makeCapturedSession
            // + resolveCapturedEpisode 已接）
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 6
            ) { [weak self] in
                guard let self, !self.dismantled,
                      self.capturePublished,
                      let webView = self.webView
                else { return }
                DiaryStore.shared.add(
                    "截流切原生未被接管，回网页播放"
                        + " 平台=" + target.accountId)
                self.resetCapture()
                if self.closeTracker?.reason
                    == "自动切原生" {
                    self.closeTracker?.reason = ""
                }
                webView.evaluateJavaScript(
                    "document.querySelectorAll('video')"
                        + ".forEach(function(v){"
                        + "try{v.muted=false;"
                        + "var p=v.play();"
                        + "if(p&&p.catch)p.catch("
                        + "function(){});}catch(e){}});",
                    completionHandler: nil)
            }
        }

        private static func captureHash(_ url: URL) -> String {
            SHA256.hash(
                data: Data(url.absoluteString.utf8))
                .prefix(8)
                .map { String(format: "%02x", $0) }
                .joined()
        }

        func noteManualReload() {
            // 229 手动刷新同样保位置，并清终止退避
            // 账：用户自己点的重试不该被两分钟退避
            // 记着，刷新后真再死照常自动恢复一次。
            // 已有待恢复位置（终止时认的 seek 目标）
            // 不覆盖，那个比旧位置新
            lastTerminationAt = nil
            if pendingRecoveryPos == nil,
               captureWebPosition > 5,
               captureWebDuration > 100 {
                pendingRecoveryPos = captureWebPosition
            }
            resetCapture()
            autoplayInjected = false
            watchdogToken += 1
            noteLoadStarted()
        }

        /// 恢复续播（229）：正片重新确认后等 2.5
        /// 秒让官方先续，官方已续到目标 ±10 秒就
        /// 不跳（别和官方打架），否则 seekFrac 跳
        /// 回。核对和动作两行日记，恢复到底接上
        /// 没有不用靠猜
        private func scheduleRecoverySeekIfNeeded(
            dur: Double
        ) {
            guard let pending = pendingRecoveryPos,
                  !recoverySeekScheduled
            else { return }
            recoverySeekScheduled = true
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 2.5
            ) { [weak self] in
                guard let self, !self.dismantled,
                      self.pendingRecoveryPos == pending
                else { return }
                self.pendingRecoveryPos = nil
                let current = self.captureWebPosition
                let total = self.captureWebDuration > 100
                    ? self.captureWebDuration : dur
                DiaryStore.shared.add(
                    "网页恢复续播核对：目标"
                        + "\(safeSecondsInt(pending))秒"
                        + " 当前\(safeSecondsInt(current))秒"
                        + " 时长\(safeSecondsInt(total))秒"
                        + " 平台="
                        + (self.target?.accountId ?? ""))
                if abs(current - pending) <= 10 {
                    DiaryStore.shared.add(
                        "网页恢复续播：官方已续到"
                            + "\(safeSecondsInt(current))秒"
                            + "（目标±10秒内），不跳")
                    return
                }
                guard pending > 5, total > 100,
                      pending < total - 5,
                      let webView = self.webView
                else {
                    DiaryStore.shared.add(
                        "网页恢复续播：目标贴边或时长"
                            + "不可信，不跳")
                    return
                }
                self.sendControl(
                    "seekFrac:\(pending / total)",
                    in: webView)
                DiaryStore.shared.add(
                    "网页恢复续播：已发 seekFrac 跳回"
                        + "\(safeSecondsInt(pending))秒")
            }
        }

        /// 打开回退官方页统一入口（196）：其余
        /// 平台保持指纹 UA 认 VIP。爱奇艺按落点
        /// 分形态（日记 #558）——www 原页是桌面
        /// 线，用源声明桌面 UA+1280 视口，旧版
        /// 一律切移动 UA 等于回退也恒落 m 站试看；
        /// 回退地址真在 m 站才移动。截流 hook 是
        /// document-start
        /// 全 frame 用户脚本，导航后自动重装，
        /// 这里只清候选池不关截流。自动播由
        /// hints 脚本（官方根域已放行）+ didFinish
        /// 通用补播双路承接
        private func loadFallbackPage(
            _ webView: WKWebView, url: URL
        ) {
            // 回退官方页即 page 线（199）：route
            // 与 hints 判定同步更新，不再顶着
            // embed 路线名播官方页
            route = "page"
            hintsLineRoute = "page"
            currentLineName = "原官方页"
            currentLine = resolveLine(
                url: url, route: "page")
            if let target, target.accountId == "iqiyi" {
                // iqiyiUserAgent 只认 www 桌面线和
                // m 站；回退地址落在别的子域时保持
                // 当前 UA，不擅自换终端形态
                if let userAgent = target.iqiyiUserAgent(
                    route: "page", url: url) {
                    currentUserAgent = userAgent
                    webView.customUserAgent = userAgent
                }
                logIqiyiPlannedShape(
                    "回退原页", url: url, routeText: "page")
            }
            applyLineShape(url: url, route: "page")
            autoplayInjected = false
            webView.load(URLRequest(url: url))
        }

        /// 标记切线宽限起点（212）：随后旧导航
        /// 中断错误不判失败，见 switchGraceUntil
        private func markSwitchGrace() {
            switchGraceUntil = Date()
                .addingTimeInterval(4)
        }

        /// 中断类错误判定（212）：cancelled、
        /// 连接中断、帧框加载已中断
        /// （WebKitErrorDomain 102）
        private func isInterruptionError(
            _ error: Error
        ) -> Bool {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain {
                return nsError.code
                    == NSURLErrorCancelled
                    || nsError.code
                    == NSURLErrorNetworkConnectionLost
            }
            return nsError.domain
                == "WebKitErrorDomain"
                && nsError.code == 102
        }

        /// 多线路聚合切线（198）：按 priority
        /// 串行试下一条 playable 线，每线只试
        /// 一次、playable=false 永不试（腾讯受
        /// 限 embed 恒 400 不硬打），每线用自带
        /// UA 不混身份。自动切线受回退冷却门控
        /// 防反复打官方招风控；手动重试绕冷却。
        /// 成功切线返回 true
        @discardableResult
        private func tryNextLine(
            _ webView: WKWebView, token: String,
            reason: String, manual: Bool = false
        ) -> Bool {
            guard let target, !lineSwitching,
                  !needsRelogin, !dismantled
            else { return false }
            if playingSeen, token != "trialSegment" {
                return false
            }
            // 201 腾讯/爱奇艺播放器出不来死门一：
            // 旧版全段线保护——当前线标全段预期
            // 时无画面不切走。腾讯 page 线标全段
            // 但页面无 video 无钮，保护把切线堵
            // 死、多线路聚合走不出去。无可见播
            // 放器已是当前线没出画面的实证（探针
            // 查可见尺寸），不再保护，切下一线；
            // 已开播不切的门在上面，优酷能播线
            // 不受影响
            var eligible = target.lines.filter {
                $0.playable
                    && !triedLineURLs.contains(
                        $0.url.absoluteString)
                    && $0.url != webView.url
                    && ($0.switchOn.isEmpty
                        || $0.switchOn.contains(
                            token.lowercased()))
            }
            // 死门二：switchOn 词表对不上 token
            // 时 eligible 全空、切线永不发生。无
            // 画面/试看小段是实证失败，词表没匹
            // 配上也认未试可播线串行试
            if eligible.isEmpty,
               token == "noVideo"
                || token == "trialSegment" {
                eligible = target.lines.filter {
                    $0.playable
                        && !triedLineURLs.contains(
                            $0.url.absoluteString)
                        && $0.url != webView.url
                }
            }
            // 试看切线优先全段线（198 核验）
            let next = token == "trialSegment"
                ? (eligible.first(
                    where: { $0.fullSegmentExpected })
                   ?? eligible.first)
                : eligible.first
            guard let next else { return false }
            // 死门三：旧版自动切一次就记 10 分钟
            // 回退冷却，第二次切线被冷却堵死走手
            // 动，多线路只走得出去一条。线路表是
            // 源声明的串行试线、每线只试一次，本
            // 集自动切线封顶 3 次防连环打官方，
            // 不再借回退冷却账本封死
            if !manual,
               triedLineURLs.count > 2 {
                pendingManualFallback = true
                onLoading(false)
                onStalled()
                onError(
                    "当前线路暂时不可用，点重试切换"
                        + "线路，或继续等待。")
                return false
            }
            if !manual, token != "noVideo",
               token != "trialSegment",
               fallbackCoolingDown() {
                pendingManualFallback = true
                DiaryStore.shared.add(
                    "多线路：\(reason)，回退冷却中"
                        + "不自动切线，手动重试切"
                        + (next.name.isEmpty
                           ? next.route : next.name))
                onLoading(false)
                onStalled()
                onError(
                    "当前线路暂时不可用，点重试切换"
                        + "线路，或继续等待。")
                return false
            }
            // 自动切线不再记回退冷却（201 死门
            // 三）：封顶靠 triedLineURLs 每线一
            // 次+本集自动切 2 次，冷却账本只管
            // 回退官方页不封线路表
            guard autoLoadAllowed(manual: manual)
            else {
                // 限流不是死线：4秒后仍未播补切
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 4.2
                ) { [weak self, weak webView] in
                    guard let self, let webView,
                          !self.playingSeen,
                          !self.dismantled
                    else { return }
                    _ = self.tryNextLine(
                        webView, token: token,
                        reason: reason)
                }
                return false
            }
            lineSwitching = true
            switchCount += 1
            lastSwitchReason = reason
            let previousLine = lineDisplayName
            currentLineName = next.name
            currentLine = next
            triedLineURLs.insert(
                next.url.absoluteString)
            if let fallback = fallbackURL,
               next.url == fallback {
                fallbackTried = true
            }
            pendingManualFallback = false
            route = next.route.isEmpty
                ? route : next.route
            // 切线 hints 更新（199）：记当前线
            // route 供 didCommit/didFinish 纠正
            // JS；线 route 未声明且切的是回退
            // 官方页按 page，未声明又非回退不
            // 干预（JS 线路表匹配/主线判定兜底，
            // 不擅自放宽 embed 安全模式）
            hintsLineRoute = !next.route.isEmpty
                ? next.route
                : (fallbackURL != nil
                    && next.url == fallbackURL
                    ? "page" : nil)
            if hintsLineRoute == "page" {
                route = "page"
            }
            watchdogToken += 1
            resetCapture()
            autoplayInjected = false
            stopAllMedia(in: webView)
            // 切线 UA 不串台（201）+ 爱奇艺分形态
            // （日记 #558）：爱奇艺先按下一线的真
            // 形态定——www page 线桌面 UA（线自带
            // 桌面串用自带，没自带或自带错形态就
            // 捞源声明，旧版没自带一律移动 UA，
            // 桌面线切过去还是 m 站形态），lite/m
            // 线移动 UA 作兜底（桌面 UA 带进 m 页
            // 排版顶偏/播放器出不来，那件还在）。
            // 路线没声明时 route 变量还顶着旧线
            // 的名，这里用 hintsLineRoute/空串让
            // 主机说了算。embed 和其余平台不进
            // 这条，照旧自带 UA 优先
            let nextRouteText = hintsLineRoute
                ?? next.route
            if let userAgent = target.iqiyiUserAgent(
                route: nextRouteText, url: next.url,
                lineUserAgent: next.userAgent) {
                currentUserAgent = userAgent
            } else if !next.userAgent.isEmpty {
                currentUserAgent = next.userAgent
            } else if next.route == "embed",
                      !target.userAgent.isEmpty {
                // embed 线用源声明 UA，不带初始
                // lite 线的移动纠偏进桌面契约
                currentUserAgent = target.userAgent
            } else {
                currentUserAgent =
                    target.effectiveUserAgent
            }
            webView.customUserAgent = currentUserAgent
            noteLoadStarted()
            DiaryStore.shared.add(
                "多线路切换：\(reason)，切"
                    + (next.name.isEmpty
                       ? next.route : next.name)
                    + " 线路 priority="
                    + "\(next.priority) 平台="
                    + target.accountId
                    + " 旧页=" + previousLine
                    + " 退出=切线"
                    + (manual ? "(手动)" : "(自动)"))
            logIqiyiPlannedShape(
                "切线", url: next.url,
                routeText: nextRouteText)
            applyLineShape(
                url: next.url, route: nextRouteText)
            onError(nil)
            onLoading(true)
            onFallback()
            markSwitchGrace()
            // 228 切 lite/m 线前轻量注入核对一行：
            // 同 WebView 同库本不该变，变了就是官方
            // 页自己种/清的，m 线认不认会话先有账。
            // 枚举本地库很快，等它记完再 load，账
            // 才是真「切线前」不是和加载赛跑
            if next.route == "lite",
               ["tencent", "iqiyi", "youku"]
                   .contains(target.accountId) {
                let moduleId = target.moduleId
                let platform = target.accountId
                let nextURL = next.url
                Task { @MainActor [weak self, weak webView] in
                    await SessionSyncCoordinator.shared
                        .logPlaybackCookieCheck(
                            moduleId: moduleId,
                            platform: platform,
                            timing: "切lite/m线前",
                            light: true)
                    guard let self, let webView,
                          !self.dismantled else { return }
                    webView.load(URLRequest(url: nextURL))
                    self.lineSwitching = false
                }
                return true
            }
            webView.load(URLRequest(url: next.url))
            lineSwitching = false
            return true
        }

        /// 裸开兜底（198 腾讯出画面优先）：无
        /// 可切线且页面无 video/iframe 时，撤掉
        /// 藏边框/铺满干预让官方页原样呈现并点
        /// 播放钮——藏27 误藏播放器容器是无画
        /// 面嫌疑之一。只在页内撤销不重载、不
        /// 多打官方请求；只试一次
        private func bareUnhideRetry(
            _ webView: WKWebView
        ) {
            guard !bareRetryTried, hasNativeHints
            else { return }
            bareRetryTried = true
            bareMode = true
            bareAt = Date()
            onBareMode(true)
            DiaryStore.shared.add(
                "内嵌网页播放无画面，裸开兜底撤"
                    + "藏边框干预先出画面 平台="
                    + (target?.accountId ?? ""))
            // 锁滚动一并撤（199 裸开撤干净）：
            // 官方页原样呈现要能滚到播放器
            webView.scrollView.isScrollEnabled = true
            webView.scrollView.bounces = true
            webView.evaluateJavaScript(
                #"""
                (function(){try{if(window.__lvguoRestoreBare)window.__lvguoRestoreBare();window.__lvguoBare=1;['lvguo-fill-css','lvguo-generic-fill','lvguo-hide-css'].forEach(function(id){var el=document.getElementById(id);if(el)el.remove();});if(!window.__lvguoRestoreBare){document.querySelectorAll('*').forEach(function(el){try{if(el.style&&el.style.display==='none')el.style.removeProperty('display');}catch(e){}});if(document.body){document.body.style.removeProperty('overflow');}document.documentElement.style.removeProperty('overflow');document.querySelectorAll('video,iframe,canvas,[class*="player"],[class*="txp"],[class*="iqp"]').forEach(function(el){try{['position','inset','z-index','width','height','max-width','max-height','transform','margin','background'].forEach(function(pr){el.style.removeProperty(pr);});}catch(e){}});}var cands=document.querySelectorAll('.txp_btn_play,[class*="btn_play"],[class*="play_btn"],[class*="playBtn"],[aria-label*="播放"]');for(var i=0;i<cands.length;i++){var r=cands[i].getBoundingClientRect();var tx=(cands[i].innerText||cands[i].getAttribute('aria-label')||'');if(r.width>0&&r.height>0&&r.width<320&&r.height<200&&!/(登录|开通|会员|下载|App|APP)/.test(tx)){try{cands[i].click();}catch(e){}break;}}}catch(e){}})()
                """#,
                completionHandler: nil)
            // 222 裸开撤掉藏边框后官方报错可能才
            // 露出来，隔 1.5 秒再抓一次；25 秒遮罩
            // 据此降级，不把刚露出的证据再盖上
            let token = stallToken
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 1.5
            ) { [weak self] in
                guard let self, token == self.stallToken,
                      !self.dismantled else { return }
                self.probePageThen(timing: "裸开后") {}
            }
        }

        /// 手动重试直达官方页（195）：待手动回退
        /// 置位时用户点重试/刷新即打开官方页，
        /// 绕过回退冷却（冷却只防自动反复打招
        /// 风控，不封死官方页）。不清除冷却账本：
        /// 下一集自动回退仍受门控，真播起来才
        /// 由 notePlaying 清。返回 true 表示已
        /// 接管本次刷新，调用方不再 reload 当前页
        func consumeManualFallback(
            _ webView: WKWebView
        ) -> Bool {
            // 多线路手动切线（198）：待手动时先
            // 切下一可播线（绕冷却），无线可切
            // 才走原页回退旧路
            if pendingManualFallback,
               tryNextLine(
                   webView, token: "noVideo",
                   reason: "用户手动重试",
                   manual: true)
                || tryNextLine(
                    webView, token: "trialSegment",
                    reason: "用户手动重试",
                    manual: true)
                || tryNextLine(
                    webView, token: "http>=400",
                    reason: "用户手动重试",
                    manual: true)
                || tryNextLine(
                    webView, token: "shortSegment",
                    reason: "用户手动重试",
                    manual: true) {
                return true
            }
            guard pendingManualFallback,
                  let fallback = fallbackURL,
                  !fallbackTried,
                  webView.url != fallback
            else { return false }
            pendingManualFallback = false
            fallbackTried = true
            watchdogToken += 1
            resetCapture()
            autoplayInjected = false
            noteLoadStarted()
            DiaryStore.shared.add(
                "内嵌网页播放：用户手动重试直达官方页 "
                    + "\(fallback.host ?? "?")"
                    + "\(fallback.path)"
                    + "（绕回退冷却，账本保留）")
            onError(nil)
            onLoading(true)
            onFallback()
            markSwitchGrace()
            loadFallbackPage(webView, url: fallback)
            return true
        }

        /// 卡死看守（181 重写）：进度脚本无条件
        /// 装，playing 信号不再依赖 hints，无
        /// hints/需重登也启动看守。9 秒未播且有
        /// 回退路线切原页（需重登不切，用户可能
        /// 正在页内登录）；16 秒未播唤顶栏+提示
        /// 给出口；25 秒仍未播摆重试/继续等待，
        /// 不让用户对着黑屏干等。旧版无 hints
        /// 看守不启动、16 秒只记日记
        /// 首载（189）：爱优腾三平台先等源存档
        /// 会话注入网页库再加载，embed 首帧认
        /// VIP 最高清，不匿名开播试看 720P。注入
        /// 6 秒封顶（197 爱奇艺只播试看小段：
        /// 会话没注入完就加载等于匿名开播，官方
        /// 只发试看流；先保证认 VIP 播全段，
        /// 多等几秒比试看强），超时照常加载不卡
        /// 黑屏（注入
        /// 落地晚了下次进页生效）；需重登不等待，
        /// 页内登录入口立刻可见。看守从真加载
        /// 起算，不被注入等待吃掉 9 秒回退窗口
        private var initialLoadStarted = false
        func beginInitialLoad(
            _ webView: WKWebView,
            target: WebPlaybackTarget
        ) {
            guard !initialLoadStarted else { return }
            initialLoadStarted = true
            triedLineURLs.insert(
                target.url.absoluteString)
            currentLineName = target.lines.first {
                $0.url == target.url && !$0.name.isEmpty
            }?.name ?? ""
            // 228 首载定线：归一成 fallback 时地址
            // 未必和 page 线逐字相同，resolveLine
            // 按路线补认，超时/视口声明才拿得到
            currentLine = resolveLine(
                url: target.url, route: target.route)
            if currentLineName.isEmpty {
                currentLineName = currentLine?.name ?? ""
            }
            if !target.lines.isEmpty {
                DiaryStore.shared.add(
                    "多线路聚合：共\(target.lines.count)线"
                        + " 可播"
                        + "\(target.lines.filter(\.playable).count)线"
                        + " 平台=" + target.accountId)
            }
            currentUserAgent = target.effectiveUserAgent
            webView.customUserAgent = currentUserAgent
            logIqiyiPlannedShape(
                "首载", url: target.url,
                routeText: target.route)
            // 227：首载桌面线在会话注入等待之前就
            // 预置真 bounds（容器无尺寸时 1280x720），
            // load() 那一拍页面读到的必是桌面宽
            applyLineShape(
                url: target.url, route: target.route)
            let needsSession = ["tencent", "iqiyi",
                                "youku"]
                .contains(target.accountId)
                && !target.needsRelogin
            guard needsSession
                    || target.accountId == "tencent" else {
                noteLoadStarted()
                webView.load(URLRequest(url: target.url))
                return
            }
            if needsSession {
                DiaryStore.shared.add(
                    "播放前注入会话：平台\(target.accountId)"
                        + " 路线\(target.route.isEmpty ? "主" : target.route)"
                        + "，注入完成再加载认VIP")
            }
            let moduleId = target.moduleId
            let platform = target.accountId
            let loadURL = target.url
            let waitSession = needsSession
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                // 229 资源拦截表编译并进首载等待：
                // 和会话注入并行跑，300ms 没编完就
                // 无表照常加载（编译晚到会自己挂上，
                // 后续重载/切线吃得到），拦截永远不
                // 许拖起播
                var rulesTask: Task<Void, Never>?
                if platform == "tencent" {
                    rulesTask = Task { @MainActor in
                        await self
                            .installTencentContentRules(
                                webView)
                    }
                }
                if waitSession {
                    await withTaskGroup(
                        of: Void.self
                    ) { group in
                        group.addTask { @MainActor in
                            await SessionSyncCoordinator
                                .shared
                                .preparePlaybackSession(
                                    moduleId: moduleId,
                                    platform: platform)
                        }
                        group.addTask {
                            try? await Task.sleep(
                                nanoseconds:
                                    6_000_000_000)
                        }
                        await group.next()
                        group.cancelAll()
                    }
                }
                if let rulesTask {
                    for _ in 0..<6
                    where !self.contentRulesSettled {
                        try? await Task.sleep(
                            nanoseconds: 50_000_000)
                    }
                    if !self.contentRulesSettled {
                        DiaryStore.shared.add(
                            "腾讯资源拦截表300ms没编完，"
                                + "无表照常加载")
                    }
                    _ = rulesTask
                }
                guard !self.dismantled else { return }
                self.noteLoadStarted()
                webView.load(URLRequest(url: loadURL))
            }
        }

        private var contentRulesSettled = false

        /// 腾讯资源拦截（229，只腾讯）：桌面原页
        /// 的遥测和推荐区图片是 WebContent 内存/
        /// CPU 的大头，播放用不上。遥测域整域拦
        /// （if-domain v.qq.com，只在这站生效），
        /// 图片只拦 image 类型的两个封面/社区图
        /// 域。绝不拦 pbaccess、gtimg.cn/qpic 整
        /// 域、cdn-go 整域、media 和广告投放域
        /// ——取流、播放器脚本和贴片都住在那儿，
        /// 拦错一个就是播不了。snowflake 全名没
        /// 实测到，不猜域名
        @MainActor
        private func installTencentContentRules(
            _ webView: WKWebView
        ) async {
            defer { contentRulesSettled = true }
            let telemetry = [
                "galileotelemetry.tencent.com",
                "otheve.beacon.qq.com",
                "h.trace.qq.com",
                "aegis.cdn-go.cn",
                "rpt.gdt.qq.com",
            ]
            let images = [
                "community.image.video.qpic.cn",
                "tvpic.gtimg.cn",
            ]
            func rule(
                _ host: String, imageOnly: Bool
            ) -> [String: Any] {
                var trigger: [String: Any] = [
                    "url-filter": "^https?://"
                        + host.replacingOccurrences(
                            of: ".", with: "\\.")
                        + "[:/]",
                    "url-filter-is-case-sensitive": false,
                    "if-domain": ["v.qq.com"],
                ]
                if imageOnly {
                    trigger["resource-type"] = ["image"]
                }
                return [
                    "trigger": trigger,
                    "action": ["type": "block"],
                ]
            }
            let rules = telemetry.map {
                rule($0, imageOnly: false)
            } + images.map {
                rule($0, imageOnly: true)
            }
            guard let data = try? JSONSerialization
                    .data(withJSONObject: rules),
                  let json = String(
                      data: data, encoding: .utf8),
                  let store = WKContentRuleListStore
                      .default()
            else {
                DiaryStore.shared.add(
                    "腾讯资源拦截表没编出来"
                        + "（JSON/存储不可用），无表加载")
                return
            }
            if let list = try? await store
                .compileContentRuleList(
                    forIdentifier:
                        "lvguo-tencent-229-v1",
                    encodedContentRuleList: json) {
                webView.configuration
                    .userContentController.add(list)
                DiaryStore.shared.add(
                    "腾讯资源拦截表已装：遥测"
                        + "\(telemetry.count)域全拦"
                        + "（限v.qq.com）、图片"
                        + "\(images.count)域只拦image")
            } else {
                DiaryStore.shared.add(
                    "腾讯资源拦截表编译失败，无表加载")
            }
        }

        private static let stallProbeJS: String = #"""
        (function(){try{var vs=document.querySelectorAll('video');var v=vs[0];var btns=0;document.querySelectorAll('[class*="btn_play"],[class*="play_btn"],[class*="play-btn"],[class*="playBtn"]').forEach(function(el){var r=el.getBoundingClientRect();if(r.width>0&&r.height>0)btns++;});return 'video='+vs.length+' ready='+(v?v.readyState:-1)+' paused='+(v?v.paused:'-')+' dur='+(v&&isFinite(v.duration)?Math.round(v.duration):-1)+' playBtn='+btns+' iframe='+document.querySelectorAll('iframe').length;}catch(e){return 'probeErr';}})()
        """#

        /// 空 video 判定 JS（203）：可见 video
        /// 全是空壳（ready=0/无时长/videoWidth=0/
        /// currentTime~0/无 buffered）才回 empty；
        /// 任一有数据回 has；大尺寸跨域 iframe
        /// 播放器读不到内层回 iframe 豁免不切；
        /// 密码框/异常回 skip。paused 不参与判定
        private static let emptyVideoProbeJS: String = #"""
        (function(){try{if(document.querySelector('input[type="password"]'))return 'skip|pwd';var vids=[];function collect(doc){try{var vs=doc.querySelectorAll('video');for(var i=0;i<vs.length;i++)vids.push(vs[i]);}catch(e){}}collect(document);var frames=document.querySelectorAll('iframe');var crossBig=false;var vw0=window.innerWidth||1;var vh0=window.innerHeight||1;for(var f=0;f<frames.length;f++){var fr=frames[f];var r=fr.getBoundingClientRect();var big=r.width*r.height>0.5*vw0*vh0;try{if(fr.contentDocument)collect(fr.contentDocument);else if(big)crossBig=true;}catch(e){if(big)crossBig=true;}}var vis=[];for(var i=0;i<vids.length;i++){var v=vids[i];try{var rc=v.getBoundingClientRect();var st=getComputedStyle(v);if(rc.width>40&&rc.height>40&&st.display!=='none'&&st.visibility!=='hidden')vis.push(v);}catch(e){}}if(!vis.length)return 'none|f='+frames.length;for(var j=0;j<vis.length;j++){var x=vis[j];var buf=0;try{buf=x.buffered?x.buffered.length:0;}catch(e){}var has=(x.readyState>=1&&isFinite(x.duration)&&x.duration>0)||x.readyState>=2||x.videoWidth>0||x.currentTime>0.5||buf>0;if(has)return 'has|ready='+x.readyState+' dur='+(isFinite(x.duration)?Math.round(x.duration):-1)+' vw='+x.videoWidth;}for(var k=0;k<vis.length;k++){if(vis[k].currentSrc&&vis[k].networkState===2)return 'loading|v='+vis.length+' ready='+vis[k].readyState;}if(crossBig)return 'iframe|v='+vis.length;var v0=vis[0];return 'empty|v='+vis.length+' ready='+v0.readyState+' dur='+(isFinite(v0.duration)?Math.round(v0.duration):-1)+' vw='+v0.videoWidth+' ct='+(v0.currentTime||0).toFixed(1)+' net='+v0.networkState;}catch(e){return 'skip|err';}})()
        """#

        // MARK: - 页面诊断（222 官方报错/登录观察/画质）

        private var lineDisplayName: String {
            if !currentLineName.isEmpty {
                return currentLineName
            }
            return route.isEmpty ? "主线" : route
        }

        /// 页面文案脱敏：错误码要留（70013069.4
        /// 这类别再只活在截图里），账号类长数字/
        /// 邮箱/链接/长串一律抹掉，再截断。上限
        /// 220 与探针 JS 对齐（旧版 JS 给 180、
        /// 这里砍 160，尾巴无声没了）；真截断了
        /// 补省略号，日记里分得清原文就到这还是
        /// 被宿主砍的
        static func sanitizedPageText(
            _ raw: String, limit: Int = 220
        ) -> String {
            var text = raw
                .replacingOccurrences(
                    of: "\\s+", with: " ",
                    options: .regularExpression)
                .trimmingCharacters(
                    in: .whitespacesAndNewlines)
            // 先护住错误码，免得被长数字规则抹掉
            var codes: [String] = []
            if let regex = try? NSRegularExpression(
                pattern: "错误码[:： ]*([0-9]+(?:\\.[0-9]+)?)") {
                let matches = regex.matches(
                    in: text,
                    range: NSRange(
                        text.startIndex..., in: text))
                for match in matches.reversed() {
                    guard match.numberOfRanges > 1,
                          let range = Range(
                            match.range(at: 1), in: text)
                    else { continue }
                    codes.append(String(text[range]))
                    text.replaceSubrange(
                        range,
                        with: "\u{1}CODE\(codes.count - 1)\u{1}")
                }
                codes.reverse()
                // reversed 替换后占位序号是倒的：
                // 占位 i 对应 codes 原序第 count-1-i，
                // 下面恢复时按这个对账
            }
            // 账号规则分两条：带冒号的标签后面整
            // 段抹（昵称是中文也跑不掉），没冒号的
            // 只抹标识形长串。旧版一条 \S+ 通吃，
            // 「请用微信扫码登录」会被吃到句尾，
            // 正是试看墙最要看的那半句
            let rules: [(String, String)] = [
                ("https?://\\S+", "[链接]"),
                ("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+",
                 "[邮箱]"),
                ("(?i)(qq|账号|手机号?|微信号?|uin|skey"
                    + "|token|昵称|用户名|会员名)"
                    + "\\s*[:：]\\s*\\S+", "[账号]"),
                ("(?i)(qq|账号|手机|微信|uin|skey|token)"
                    + "\\s*[A-Za-z0-9_\\-]{4,}", "[账号]"),
                ("[0-9]{9,}", "[长数字]"),
                ("[A-Za-z0-9_\\-]{20,}", "[串]"),
            ]
            for (pattern, replacement) in rules {
                text = text.replacingOccurrences(
                    of: pattern, with: replacement,
                    options: .regularExpression)
            }
            for index in codes.indices {
                let placeholder =
                    "\u{1}CODE\(codes.count - 1 - index)\u{1}"
                text = text.replacingOccurrences(
                    of: placeholder, with: codes[index])
            }
            return text.count > limit
                ? String(text.prefix(limit)) + "…"
                : text
        }

        /// 发探针并收齐各 frame 回报（固定收集窗，
        /// 跨域子 frame 数宿主不知道，没法等齐）；
        /// 完成回调必达，切线前先抓再切靠它排序
        private func collectDiagnostics(
            kind: String, wait: TimeInterval = 0.7,
            completion: @escaping ([[String: Any]]) -> Void
        ) {
            guard let webView else {
                completion([])
                return
            }
            diagCounter += 1
            let id = "d\(diagCounter)x"
                + "\(Int(Date().timeIntervalSince1970) % 100000)"
            diagPending[id] = []
            webView.evaluateJavaScript(
                "window.postMessage('lvguoDiagReq:"
                    + kind + ":" + id + "','*');",
                completionHandler: nil)
            DispatchQueue.main.asyncAfter(
                deadline: .now() + wait
            ) { [weak self] in
                guard let self else {
                    completion([])
                    return
                }
                completion(
                    self.diagPending.removeValue(
                        forKey: id) ?? [])
            }
        }

        /// 探页面（报错+登录观察）后才做下一步：
        /// 8 秒切线、空 video 切线、试看切线、官方
        /// 错误页回退、25 秒遮罩都走这里，证据先
        /// 进日记，页面再被切走或盖住
        private func probePageThen(
            timing: String,
            wait: TimeInterval = 0.7,
            _ next: @escaping () -> Void
        ) {
            // 需重登时页上是登录入口，下载/开通
            // 文案不是播放报错，不探不记
            guard !needsRelogin else {
                next()
                return
            }
            // 228 切线前调用方传 1.2 秒：桌面重页
            // 面 5000 元素扫描+子 frame 转发，0.7
            // 秒收集窗可能没跑完就切了，证据就是
            // 这样丢的。定时观察不赶时间也无妨，
            // 默认仍 0.7 不拖慢遮罩出口
            collectDiagnostics(kind: "page", wait: wait) {
                [weak self] frames in
                self?.processPageProbe(
                    frames, timing: timing)
                next()
            }
        }

        private func handleDiagMessage(
            _ message: WKScriptMessage
        ) {
            guard let body = message.body as? [String: Any]
            else { return }
            let kind = body["kind"] as? String ?? ""
            let host = message.frameInfo.request.url?.host
                ?? (body["host"] as? String ?? "")
            if kind == "fullscreen" {
                // 全屏进出（222）：同事件 1.5 秒内
                // 只记一次（video 与 document 事件
                // 常成对来）
                let detail = String(
                    (body["detail"] as? String ?? "")
                        .prefix(32))
                let key = detail + "|" + host
                let now = Date()
                guard key != lastFullscreenLog
                        || now.timeIntervalSince(
                            lastFullscreenAt) > 1.5
                else { return }
                lastFullscreenLog = key
                lastFullscreenAt = now
                DiaryStore.shared.add(
                    "网页全屏：\(detail) 平台="
                        + (target?.accountId ?? "")
                        + " 线路=" + lineDisplayName
                        + " frame="
                        + (message.frameInfo.isMainFrame
                           ? "主" : "子")
                        + " host=" + host)
                return
            }
            // 只认宿主刚发过的探针 id，页面自己
            // 伪造的回报进不了日记
            guard let id = body["id"] as? String,
                  diagPending[id] != nil
            else { return }
            var frame = body
            frame["__main"] = message.frameInfo.isMainFrame
            frame["__host"] = host
            diagPending[id]?.append(frame)
        }

        /// 切线前取证全套（228）：桌面线先 await
        /// 综合探针回报（video 实况/脚本错误/资
        /// 源主机），再跑页面探针（收集窗放宽到
        /// 1.2 秒），两样都进日记才放行切线。旧版
        /// 只有页面探针且无文案时静默，腾讯桌面
        /// 线被切走那一拍到底什么样从没留下过
        private func probeBeforeSwitchThen(
            _ webView: WKWebView?, timing: String,
            _ next: @escaping () -> Void
        ) {
            guard let webView else {
                probePageThen(timing: timing, wait: 1.2, next)
                return
            }
            probeDesktopLine(webView, timing: timing) {
                [weak self] in
                guard let self else {
                    next()
                    return
                }
                self.probePageThen(
                    timing: timing, wait: 1.2, next)
            }
        }

        /// 报错文案进日记 + 登录态观察。报错分两
        /// 档：错误码/不支持/失败类与试看/开通算
        /// 官方提示在场（遮罩要降级），纯下载横幅
        /// 只记日记不降级
        private func processPageProbe(
            _ frames: [[String: Any]], timing: String
        ) {
            // 228 永不沉默：旧版没报错文案就一行不
            // 写，日记分不清探针没跑、frame 没回报
            // 还是页面真干净。汇总行恒写——时机、
            // 回报 frame 数、逐 frame 的 host/主子/
            // errors 数/登录钮/头像出处，零回报明写。
            // 密码框 frame 只记在场不读文案（同下）
            if frames.isEmpty {
                DiaryStore.shared.add(
                    "页面探针汇总：平台="
                        + (target?.accountId ?? "")
                        + " 线路=" + lineDisplayName
                        + " 时机=" + timing
                        + " 回报frame=0（探针发出去了，"
                        + "收集窗内没有frame回报）")
            } else {
                let totalErrors = frames.reduce(0) {
                    $0 + (($1["errors"] as? [String])?
                        .count ?? 0)
                }
                let parts: [String] =
                    frames.prefix(6).map { frame in
                        let host = frame["__host"]
                            as? String ?? "?"
                        let main = frame["__main"]
                            as? Bool ?? false
                        if frame["password"] as? Bool
                            == true {
                            return (main ? "主" : "子")
                                + "@" + host + "(密码框,不读)"
                        }
                        var part = (main ? "主" : "子")
                            + "@" + host
                        part += " errors="
                            + "\((frame["errors"] as? [String])?.count ?? 0)"
                        part += " 登录钮="
                            + ((frame["loginBtn"] as? Bool
                                ?? false) ? "有" : "无")
                        part += " 头像="
                            + ((frame["loggedIn"] as? Bool
                                ?? false)
                               ? "有("
                                   + Self.sanitizedPageText(
                                       frame["loggedInDetail"]
                                           as? String ?? "无出处",
                                       limit: 140) + ")"
                               : "无")
                        part += " 试看墙="
                            + ((frame["trialWall"] as? Bool
                                ?? false) ? "有" : "无")
                        return part
                    }
                var summary: String = "页面探针汇总："
                summary += "平台="
                    + (target?.accountId ?? "")
                summary += " 线路=" + lineDisplayName
                summary += " 时机=" + timing
                summary += " 回报frame=\(frames.count)"
                summary += " errors总=\(totalErrors)"
                summary += " [" + parts.joined(
                    separator: " | ") + "]"
                if frames.count > 6 {
                    summary += "…另\(frames.count - 6)个frame未列"
                }
                DiaryStore.shared.add(summary)
            }
            let strongMarks = [
                "错误码", "不支持", "加密播放", "播放失败",
                "无法播放", "已下线", "不存在", "访问受限",
                "系统繁忙", "试看", "开通",
            ]
            for frame in frames {
                // 密码框在场是登录页/弹窗，整帧不读
                if frame["password"] as? Bool == true {
                    continue
                }
                let host = frame["__host"] as? String ?? ""
                let isMain = frame["__main"] as? Bool ?? false
                for raw in frame["errors"] as? [String]
                    ?? [] {
                    let text = Self.sanitizedPageText(raw)
                    guard !text.isEmpty else { continue }
                    if strongMarks.contains(
                        where: { text.contains($0) }) {
                        if text.contains("70013069") {
                            drmOfficialErrorSeen = true
                        }
                        if !officialErrorSeen {
                            officialErrorSeen = true
                            onOfficialError(true)
                        }
                    }
                    guard loggedErrorTexts
                        .insert(text).inserted
                    else { continue }
                    DiaryStore.shared.add(
                        "网页官方报错：平台="
                            + (target?.accountId ?? "")
                            + " 线路=" + lineDisplayName
                            + " host=" + host
                            + " frame=" + (isMain ? "主" : "子")
                            + " 时机=" + timing
                            + " 文案=" + text)
                }
                noteLoginObservation(
                    frame, host: host, isMain: isMain,
                    timing: timing)
            }
        }

        /// 登录态观察逐轮上报（222 B 路观察点，
        /// C 路 SessionSync 统一裁决）：主框架本
        /// 平台域、无密码框、宿主不认为需重登时，
        /// 每一轮探针都把看见的原样交出去——可点
        /// 登录钮、试看/开通文案、头像等已登录证
        /// 据。B 路不下失效结论、不清会话：强弱轮
        /// 攒几轮、间隔多久、头像一票否决都在
        /// noteWebLoginObservation 里，判据只一处。
        /// 日记这边强轮每页只记一次，免得轮次刷屏
        private func noteLoginObservation(
            _ frame: [String: Any], host: String,
            isMain: Bool, timing: String
        ) {
            guard isMain, !needsRelogin, let target,
                  frame["password"] as? Bool != true
            else { return }
            let domains = WebStreamCapture.domains(
                for: target.accountId)
            let hostOK = domains.isEmpty
                ? mainFrameHostAllowed(host)
                : WebStreamCapture.hostInScope(
                    host, accountId: target.accountId)
            guard hostOK else { return }
            let loginBtn =
                frame["loginBtn"] as? Bool ?? false
            let paywall = frame["paywall"]
                as? [String] ?? []
            let trialWall =
                frame["trialWall"] as? Bool ?? false
            let loggedIn =
                frame["loggedIn"] as? Bool ?? false
            // 无信息轮（什么都没看见，页头多半被
            // 藏边框藏了）也报：裁决侧拿它当无信
            // 息处理，B 路不替它筛
            let observation = WebLoginObservation(
                moduleId: target.moduleId,
                platform: target.accountId,
                pageHost: host,
                loginButtonVisible: loginBtn,
                trialOrPaywallTextVisible:
                    !paywall.isEmpty,
                loggedInEvidenceVisible: loggedIn,
                trialWallTextVisible: trialWall,
                observedAt: Date(),
                probePoint: timing + "/" + lineDisplayName)
            Task { @MainActor in
                SessionSyncCoordinator.shared
                    .noteWebLoginObservation(observation)
            }
            // 付费墙在场就记探针看见了什么，每种
            // 状态组合一行（#558）：强轮凑不齐时
            // 也能分清卡在登录钮、试看墙还是头像
            // 否决，不用再靠猜页面形态
            // 日记引文优先试看墙那句，别让同页的
            // 开通横幅抢了「请」后面那半句的位置
            let wallText = paywall.first {
                $0.contains("试看")
            } ?? paywall.first ?? ""
            if !paywall.isEmpty {
                let state = "钮\(loginBtn ? 1 : 0)"
                    + "墙\(trialWall ? 1 : 0)"
                    + "头像\(loggedIn ? 1 : 0)"
                if loginProbeStates.insert(state).inserted {
                    DiaryStore.shared.add(
                        "网页登录态探针：平台="
                            + target.accountId
                            + " 线路=" + lineDisplayName
                            + " host=" + host
                            + " 时机=" + timing
                            + " 登录钮="
                            + (loginBtn ? "有" : "无")
                            + " 试看墙="
                            + (trialWall ? "有" : "无")
                            + " 付费墙文案=有 头像证据="
                            + (loggedIn
                               ? "有("
                                   + Self.sanitizedPageText(
                                       frame["loggedInDetail"]
                                           as? String ?? "无出处",
                                       limit: 140) + ")"
                               : "无")
                            + " 文案="
                            + Self.sanitizedPageText(
                                wallText))
                }
            }
            guard loginBtn, !paywall.isEmpty,
                  !loggedIn, !loginObservationLogged
            else { return }
            loginObservationLogged = true
            DiaryStore.shared.add(
                "网页登录态观察：可见登录钮+付费墙文案"
                    + "，无头像 平台=" + target.accountId
                    + " 线路=" + lineDisplayName
                    + " host=" + host
                    + " 时机=" + timing
                    + " 试看墙=" + (trialWall ? "有" : "无")
                    + " 文案="
                    + Self.sanitizedPageText(
                        wallText)
                    + "（逐轮已报会话裁决，本行不下结论）")
        }

        /// 登录/付费墙定时观察（222）：试看播起来
        /// 后看守全停，付费墙可能十几秒后才摆出
        /// 来，光靠无画面探针会漏。每页 10/22/40
        /// 秒各看一轮——裁决要多轮加间隔（页头慢
        /// 渲染会先闪登录钮），一轮定不了案，轮
        /// 次拉开正是给头像留出一票否决的机会
        private func scheduleLoginObservations(
            token: Int
        ) {
            for delay in [10.0, 22.0, 40.0] {
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + delay
                ) { [weak self] in
                    guard let self, token == self.stallToken,
                          !self.dismantled,
                          !self.needsRelogin
                    else { return }
                    self.probePageThen(
                        timing: "\(Int(delay))秒观察") {}
                }
            }
        }

        private func scheduleQualityProbe() {
            // 229 8 秒保留再补 45 秒一次：txp 选清
            // 从高往低试、每档验 3.5 秒，8 秒那拍
            // 多半还没定档，45 秒才是最终画质
            let token = stallToken
            for seconds in [8, 45] {
                DispatchQueue.main.asyncAfter(
                    deadline: .now()
                        + TimeInterval(seconds)
                ) { [weak self] in
                    guard let self,
                          token == self.stallToken,
                          !self.dismantled,
                          !self.qualityProbesDone
                              .contains(seconds)
                    else { return }
                    self.qualityProbesDone
                        .insert(seconds)
                    if seconds == 8 {
                        self.qualityProbeDone = true
                    }
                    self.collectDiagnostics(
                        kind: "quality", wait: 0.9
                    ) { [weak self] frames in
                        self?.logQualityProbe(
                            frames, seconds: seconds)
                    }
                }
            }
        }

        /// 画质探针一行定性：菜单在不在、档位有
        /// 哪些、选中哪档、实际多高。没 frame 回报
        /// 也记一行，下一轮分得清探了没菜单还是
        /// 探针没跑
        private func logQualityProbe(
            _ frames: [[String: Any]],
            seconds: Int = 8
        ) {
            let platform = target?.accountId ?? ""
            let relevant = frames.filter { frame in
                (frame["hasVideo"] as? Bool == true)
                    || !(frame["btnSelector"]
                         as? String ?? "").isEmpty
                    || !(frame["items"]
                         as? [[String: Any]] ?? []).isEmpty
            }
            guard !relevant.isEmpty else {
                DiaryStore.shared.add(
                    "画质探针(\(seconds)秒) 平台=" + platform
                        + " 线路=" + lineDisplayName
                        + " frame=无相关回报(\(frames.count)个frame)"
                        + " 菜单钮=无 档位=无 videoHeight=0")
                return
            }
            // 实测高度回视图只读显示（223）：取
            // 各 frame 最大值（正片 video 最高，
            // 角落小窗/广告不抢），0 不回
            let heights: [Int] = relevant.compactMap {
                ($0["videoHeight"] as? NSNumber)?.intValue
            }
            if let height = heights.max(), height > 0 {
                onVideoHeight(height)
            }
            for frame in relevant.prefix(4) {
                let items = frame["items"]
                    as? [[String: Any]] ?? []
                let labels = items.compactMap {
                    $0["text"] as? String
                }.map {
                    Self.sanitizedPageText($0, limit: 24)
                }
                let selected = items.first {
                    $0["selected"] as? Bool == true
                }?["text"] as? String ?? ""
                let visibleCount = items.filter {
                    $0["visible"] as? Bool == true
                }.count
                let btn = frame["btnSelector"]
                    as? String ?? ""
                var line: String =
                    "画质探针(\(seconds)秒) 平台="
                line += platform
                line += " 线路=" + lineDisplayName
                line += " frame="
                    + ((frame["__main"] as? Bool ?? false)
                       ? "主" : "子")
                line += " host="
                    + (frame["__host"] as? String ?? "")
                line += " 菜单钮="
                    + (btn.isEmpty
                       ? "无"
                       : String(btn.prefix(60))
                           + ((frame["btnVisible"]
                               as? Bool == true)
                              ? "(可见" : "(隐藏")
                           + ","
                           + Self.sanitizedPageText(
                               frame["btnText"]
                                   as? String ?? "",
                               limit: 24) + ")")
                line += " 档位="
                    + (labels.isEmpty
                       ? "无"
                       : labels.joined(separator: "/"))
                line += " 档位可见=\(visibleCount)/\(items.count)"
                line += " 选中="
                    + (selected.isEmpty
                       ? "无"
                       : Self.sanitizedPageText(
                           selected, limit: 24))
                line += " videoHeight="
                    + "\((frame["videoHeight"] as? NSNumber)?.intValue ?? 0)"
                line += " videoWidth="
                    + "\((frame["videoWidth"] as? NSNumber)?.intValue ?? 0)"
                DiaryStore.shared.add(line)
            }
        }

        func noteLoadStarted() {
            // 裸开每页只试一次（199）：新线/回退/
            // 手动刷新是新页面，hints 干预重新
            // 在场，裸开资格随新加载重置
            // 208 裸开资格本集持久：切线重装
            // 看守不重新武装裸开闭环
            bareRetryTried = bareMode
            progressOffset = 0
            lastRawPos = -1
            lastRawDur = 0
            playingSeen = false
            stallNotified = false
            noVideoProbeDone = false
            stallErrorDone = false
            emptyVideoCandidate = false
            emptyVideoProbeDone = false
            emptyLoadingExtended = false
            noVideoInterimDone = false
            noVideoDecisionScheduled = false
            emptyTimeoutDeferScheduled = false
            // 诊断账本按页重置（222）：新线报错要
            // 重新进日记，旧线官方报错标记不带进
            // 新线误降遮罩
            if officialErrorSeen {
                officialErrorSeen = false
                onOfficialError(false)
            }
            drmOfficialErrorSeen = false
            loggedErrorTexts = []
            loginObservationLogged = false
            loginProbeStates = []
            qualityProbeDone = false
            qualityProbesDone = []
            // 229 恢复/重载后进度与控件首达要重新
            // 进日记：旧版闩锁带过重载，恢复到底
            // 接上没有在日记里看不见
            progressLogged = false
            controlStateLogged = false
            playingSince = nil
            stallDiagDone = false
            stallInterfaceScheduled = false
            stallGraceUsed = false
            stallGraceUntil = .distantPast
            recoverySeekScheduled = false
            loadStartedAt = Date()
            stallToken += 1
            let token: Int = stallToken
            // 看守装载留痕（202）：日记 #508 腾讯
            // 33 秒看守全程无记录，分不清没装/
            // 装了没触发。装载先记一笔，下轮对账
            DiaryStore.shared.add(
                "网页播放看守已装 平台="
                    + (target?.accountId ?? "")
                    + " 路线="
                    + (route.isEmpty ? "主" : route)
                    + " 线路=" + lineDisplayName
                    + " 无画面超时="
                    + "\(Int(noVideoTimeoutSeconds))秒"
                    + ((currentLine?.noVideoTimeoutMs
                        ?? 0) > 0
                       ? "(源声明)" : "(没声明,旧8秒)"))
            // 192 去掉 9 秒未播自动回退官方页：
            // embed 慢启动/广告/缓冲 9 秒未播不是
            // 被拦证据，自动再打一次官方页等于同
            // 集双倍请求自己招风控（日记 #490 优
            // 酷一分钟三载后跳 punish 验证页）。
            // 自动回退只留确定失败：导航失败/
            // HTTP>=400/官方错误页，且受 10 分钟
            // 冷却门控（见 tryFallback）；195 起
            // 加载完无视频元素也不自动回退，只摆
            // 手动重试（冷却/无视频都不封官方页）
            // 无画面切线探针（198 多线路）：8 秒
            // 仍未播且页面无 video/iframe/密码框
            // = 当前线没出画面，切下一可播线串行
            // 试（腾讯 page 无 video 优先出画面）；
            // 有 video 只等不切（广告/缓冲不误切，
            // 优酷能播线不玩坏）；无线可切裸开兜底
            scheduleNoVideoProbe(token: token)
            scheduleStallProbe(token: token)
            scheduleStallError(token: token)
            scheduleWatchdogBackup(token: token)
            // 空 video 双探（203）：8 秒探针只看
            // 元素可见性，可见空壳（ready=0 无
            // 时长）被误判有画面、爱奇艺 www 页
            // 白等不切 lite。12 秒候选+16 秒落
            // 锤，16 秒连元数据都没到才切下一线
            scheduleEmptyVideoProbe(
                token: token, delay: 12, confirm: false)
            scheduleEmptyVideoProbe(
                token: token, delay: 16, confirm: true)
            scheduleLoginObservations(token: token)
        }

        /// 看守周期兜底（202）：三档一次性定时器
        /// 任一因令牌被顶/协调器弱引用失效/主队
        /// 列延迟没触发时，每 4 秒对账补触发，
        /// 44 秒封顶。强引用协调器到兜底结束，
        /// 拆除后只停不摆错误。腾讯不出画面时
        /// 8 秒切线/裸开、16 秒探针、25 秒重试
        /// 出口必达其一，不再全程沉默
        private func scheduleWatchdogBackup(token: Int) {
            DispatchQueue.main.asyncAfter(
                deadline: DispatchTime.now() + 4
            ) { [self] in
                guard token == stallToken,
                      !dismantled, !playingSeen
                else { return }
                let age = Date()
                    .timeIntervalSince(loadStartedAt)
                // 228 兜底也认线路超时：9 秒只补实况
                // 拍，判定补触发等到点，兜底不许比
                // 正定时器更心急
                if age >= 9, !noVideoProbeDone,
                   (!noVideoInterimDone
                       || age >= noVideoTimeoutSeconds + 1) {
                    DiaryStore.shared.add(
                        "网页播放看守兜底补触发无画面探针"
                            + " 平台="
                            + (target?.accountId ?? ""))
                    fireNoVideoProbe(token: token)
                }
                if age >= 17, !stallNotified {
                    fireStallProbe(token: token)
                }
                if age >= 17, !emptyVideoProbeDone {
                    fireEmptyVideoProbe(
                        token: token, confirm: true)
                }
                if age >= max(26,
                              noVideoTimeoutSeconds + 6),
                   !stallErrorDone {
                    fireStallError(token: token)
                }
                if age < max(44,
                             noVideoTimeoutSeconds + 20) {
                    scheduleWatchdogBackup(token: token)
                }
            }
        }

        private func scheduleNoVideoProbe(token: Int) {
            // 强引用到触发（202）：弱引用协调器被
            // SwiftUI 重建释放时看守静默失效。
            // 228 第一拍仍在 8 秒（声明更短就按声
            // 明）：到没到线路超时由 fire 现算——回
            // 退原页是 noteLoadStarted 之后几毫秒才
            // 定线的，装定时器那一拍的线未必是真线
            let first = min(8.0, noVideoTimeoutSeconds)
            DispatchQueue.main.asyncAfter(
                deadline: DispatchTime.now() + first
            ) { [self] in
                fireNoVideoProbe(token: token)
            }
        }

        private func fireNoVideoProbe(token: Int) {
            guard token == stallToken,
                  !playingSeen, !dismantled,
                  !noVideoProbeDone
            else { return }
            // 228 线路超时没到不判定：腾讯 page 线
            // 声明 20 秒，8 秒先拍一轮非切线实况
            // （桌面综合探针+页面汇总）再继续等，
            // 到点才判定切线。桌面重页面播放器晚
            // 挂载是常态，8 秒无 video 不是死线证
            // 据，旧版就是在这里把桌面线切走的
            let timeout = noVideoTimeoutSeconds
            let age = Date()
                .timeIntervalSince(loadStartedAt)
            if age < timeout - 0.3 {
                if !noVideoInterimDone {
                    noVideoInterimDone = true
                    DiaryStore.shared.add(
                        "无画面探针：已等\(Int(age))秒，"
                            + "线路超时\(Int(timeout))秒"
                            + "没到，先拍实况不切线 平台="
                            + (target?.accountId ?? "")
                            + " 线路=" + lineDisplayName)
                    if let webView, !needsRelogin {
                        probeDesktopLine(
                            webView,
                            timing: "\(Int(age))秒实况(未到超时)"
                        ) { [weak self] in
                            guard let self,
                                  token == self.stallToken,
                                  !self.dismantled
                            else { return }
                            self.probePageThen(
                                timing: "\(Int(age))秒实况(未到超时,不切线)") {}
                        }
                    }
                }
                if !noVideoDecisionScheduled {
                    noVideoDecisionScheduled = true
                    DispatchQueue.main.asyncAfter(
                        deadline: .now()
                            + max(0.5, timeout - age)
                    ) { [self] in
                        fireNoVideoProbe(token: token)
                    }
                }
                return
            }
            noVideoProbeDone = true
            guard !needsRelogin,
                  let webView
            else {
                DiaryStore.shared.add(
                    "网页播放无画面探针跳过 平台="
                        + (target?.accountId ?? "")
                        + (needsRelogin
                           ? " 需重登" : " 无webView"))
                return
            }
                // 201 腾讯/爱奇艺播放器出不来：有
                // video/iframe 但不可见（0 尺寸/被
                // 藏）也算无画面，旧版只查存在就放
                // 过，裸开/切线永远不触发、黑屏干等
            webView.evaluateJavaScript(
                #"""
                (function(){try{if(document.querySelector('input[type="password"]'))return true;var els=document.querySelectorAll('video,iframe');for(var i=0;i<els.length;i++){var r=els[i].getBoundingClientRect();var st=getComputedStyle(els[i]);if(r.width>40&&r.height>40&&st.display!=='none'&&st.visibility!=='hidden')return true;}return false;}catch(e){return true;}})()
                """#
            ) { [weak self] result, _ in
                guard let self,
                      token == self.stallToken,
                      !self.playingSeen
                else { return }
                // 判定留痕（203）：旧版判有画面静默
                // 放行，日记分不清没探还是探了放行；
                // 空壳有画面假阳性靠空 video 双探
                let elapsed = Int(Date()
                    .timeIntervalSince(self.loadStartedAt))
                DiaryStore.shared.add(
                    "无画面探针判定="
                        + ((result as? Bool) == false
                           ? "无画面" : "有可见元素")
                        + " 已等\(elapsed)秒"
                        + " 线路超时="
                        + "\(Int(self.noVideoTimeoutSeconds))秒"
                        + " 平台="
                        + (self.target?.accountId ?? ""))
                guard (result as? Bool) == false
                else { return }
                // 222 切线前先抓官方报错：桌面线
                // 70013069.4 就摆在页上，旧版 8 秒
                // 直接切走，错误码只活在截图里。
                // 228 全套：桌面实况 await 回报+页面
                // 探针 1.2 秒窗，都进日记才切
                self.probeBeforeSwitchThen(
                    webView,
                    timing: "\(elapsed)秒无画面切线前"
                ) { [weak self] in
                    guard let self,
                          token == self.stallToken,
                          !self.playingSeen,
                          !self.dismantled
                    else { return }
                    if self.tryNextLine(
                        webView, token: "noVideo",
                        reason: "当前线无画面") {
                        return
                    }
                    self.bareUnhideRetry(webView)
                    self.pendingManualFallback = true
                }
                // 裸开后仍无画面时手动重试出口
                // （201）的待手动置位在探针回调里
            }
        }

        private func scheduleEmptyVideoProbe(
            token: Int, delay: Double, confirm: Bool
        ) {
            DispatchQueue.main.asyncAfter(
                deadline: DispatchTime.now() + delay
            ) { [self] in
                fireEmptyVideoProbe(
                    token: token, confirm: confirm)
            }
        }

        /// 空 video 切线（203 爱奇艺 www 页
        /// video=1 ready=0 dur=-1）：12 秒首探
        /// 命中空壳只记候选，16 秒复探仍全空
        /// 判无画面切下一线（lite 至少能播）；
        /// 候选没记上（晚挂载/定时器漏档）复探
        /// 命中先记候选再延 4 秒落锤，不误切
        /// 刚挂载还在拉元数据的 video
        private func fireEmptyVideoProbe(
            token: Int, confirm: Bool
        ) {
            guard token == stallToken,
                  !playingSeen, !dismantled,
                  !emptyVideoProbeDone,
                  !needsRelogin, let webView
            else { return }
            // 228 已延后到线路超时的复探不被兜底
            // 每 4 秒提前重跑：到点那个定时器说了算
            if confirm, emptyTimeoutDeferScheduled,
               Date().timeIntervalSince(loadStartedAt)
                   < noVideoTimeoutSeconds - 0.3 {
                return
            }
            webView.evaluateJavaScript(
                Self.emptyVideoProbeJS
            ) { [weak self] (result: Any?, _: Error?) in
                guard let self,
                      token == self.stallToken,
                      !self.playingSeen,
                      !self.dismantled,
                      !self.emptyVideoProbeDone,
                      !self.capturePublished,
                      let text = result as? String
                else { return }
                let verdict = text
                    .split(separator: "|")
                    .first.map(String.init) ?? ""
                let platform =
                    self.target?.accountId ?? ""
                // 228 空壳落锤也不许早于线路超时：
                // 光延无画面探针没用，16 秒空 video
                // 照样能把声明 20 秒的桌面线切走。
                // 16 秒命中空/拉流中先记候选，延到
                // 线路超时再落锤；这段等待顶掉下面
                // 拉流中再延 8 秒，不叠成 28 秒
                if confirm,
                   (verdict == "empty"
                       || verdict == "loading") {
                    let age = Date().timeIntervalSince(
                        self.loadStartedAt)
                    let timeout =
                        self.noVideoTimeoutSeconds
                    if age < timeout - 0.3 {
                        self.emptyVideoCandidate = true
                        self.emptyLoadingExtended = true
                        if !self.emptyTimeoutDeferScheduled {
                            self.emptyTimeoutDeferScheduled
                                = true
                            DiaryStore.shared.add(
                                "空video未到线路超时不切 "
                                    + "\(String(text.prefix(80)))"
                                    + " 平台=\(platform)"
                                    + " 已等\(Int(age))秒，"
                                    + "\(Int(timeout))秒再落锤")
                            self.scheduleEmptyVideoProbe(
                                token: token,
                                delay: max(0.5,
                                           timeout - age),
                                confirm: true)
                        }
                        return
                    }
                }
                // 拉流中空壳（203 核验 P1）：慢缓冲/
                // VIP 校验慢时 16 秒落锤会误切全段
                // 线，延 8 秒一次，仍空才切；卡死
                // 拉流 networkState 同样是 2，只延
                // 一次不无限等
                if verdict == "loading", confirm,
                   self.emptyVideoCandidate,
                   !self.emptyLoadingExtended {
                    self.emptyLoadingExtended = true
                    DiaryStore.shared.add(
                        "空video拉流中延8秒 "
                            + "\(String(text.prefix(80)))"
                            + " 平台=\(platform)")
                    self.scheduleEmptyVideoProbe(
                        token: token, delay: 8,
                        confirm: true)
                    return
                }
                guard verdict == "empty"
                        || verdict == "loading"
                else {
                    if confirm {
                        self.emptyVideoProbeDone = true
                    }
                    if self.emptyVideoCandidate
                        || confirm {
                        DiaryStore.shared.add(
                            "空video探针判定=\(verdict) "
                                + "\(String(text.prefix(80)))"
                                + " 平台=\(platform)"
                                + " 不切线")
                    }
                    self.emptyVideoCandidate = false
                    return
                }
                if !confirm {
                    self.emptyVideoCandidate = true
                    DiaryStore.shared.add(
                        "空video候选 "
                            + "\(String(text.prefix(80)))"
                            + " 平台=\(platform)"
                            + " 复探仍空且到线路超时切下一线")
                    return
                }
                if !self.emptyVideoCandidate {
                    self.emptyVideoCandidate = true
                    DiaryStore.shared.add(
                        "空video复探命中无候选账 "
                            + "\(String(text.prefix(80)))"
                            + " 平台=\(platform)"
                            + " 延4秒再落锤")
                    self.scheduleEmptyVideoProbe(
                        token: token, delay: 4,
                        confirm: true)
                    return
                }
                self.emptyVideoProbeDone = true
                DiaryStore.shared.add(
                    "空video确认无画面 "
                        + "\(String(text.prefix(80)))"
                        + " 平台=\(platform) 切下一线")
                // 222 同无画面探针：切走前先抓报错；
                // 228 全套（桌面实况 await+1.2 秒窗）
                self.probeBeforeSwitchThen(
                    webView, timing: "空video切线前"
                ) { [weak self] in
                    guard let self,
                          token == self.stallToken,
                          !self.playingSeen,
                          !self.dismantled
                    else { return }
                    if self.tryNextLine(
                        webView, token: "noVideo",
                        reason: "当前线空video无画面") {
                        return
                    }
                    self.bareUnhideRetry(webView)
                    self.pendingManualFallback = true
                }
            }
        }

        private func scheduleStallProbe(token: Int) {
            DispatchQueue.main.asyncAfter(
                deadline: DispatchTime.now() + 16
            ) { [self] in
                fireStallProbe(token: token)
            }
        }

        /// 16 秒看守（229 拆诊断和界面）：诊断探
        /// 针照拍不耽误取证；界面这边，腾讯声明
        /// 超时超过 16 秒的线等到超时再唤顶栏，
        /// 到点 video 还在拉流（有 src 且
        /// networkState=2）再宽限 4 秒一次——228
        /// 起播 17.5 秒，16 秒先弹「加载较慢」等
        /// 于在正片马上到的时候先吓主人一跳。没
        /// 声明/短超时保持 16 秒老节奏；爱奇艺优
        /// 酷的 page 线其实也声明 20 秒，这次明确
        /// 不动它们，所以新节奏只认腾讯。日记按
        /// 实际秒数写，不再写死 16
        private func fireStallProbe(token: Int) {
            guard token == stallToken,
                  !playingSeen, !dismantled,
                  !stallNotified
            else { return }
            let age = Date()
                .timeIntervalSince(loadStartedAt)
            if !stallDiagDone {
                stallDiagDone = true
                runStallDiagnostics(token: token, age: age)
            }
            let timeout = noVideoTimeoutSeconds
            let declaredLong =
                target?.accountId == "tencent"
                && (currentLine?.noVideoTimeoutMs ?? 0)
                    > 16000
            guard declaredLong else {
                notifyStalledInterface(age: age)
                return
            }
            if age < timeout - 0.3 {
                if !stallInterfaceScheduled {
                    stallInterfaceScheduled = true
                    DiaryStore.shared.add(
                        "网页播放已等\(Int(age))秒，"
                            + "腾讯线路声明超时"
                            + "\(Int(timeout))秒没到，"
                            + "诊断已拍、界面先不打扰")
                    DispatchQueue.main.asyncAfter(
                        deadline: .now()
                            + max(0.5, timeout - age)
                    ) { [self] in
                        fireStallProbe(token: token)
                    }
                }
                return
            }
            // 宽限期内的看守兜底不许提前落锤
            if Date() < stallGraceUntil { return }
            // 到点还拉流就再等 4 秒一次：network
            // State=2 且有 src 是真在拉，不是空壳
            if !stallGraceUsed, let webView {
                stallGraceUsed = true
                stallGraceUntil = Date()
                    .addingTimeInterval(4.5)
                webView.evaluateJavaScript(
                    #"""
                    (function(){try{var vs=document.querySelectorAll('video');for(var i=0;i<vs.length;i++){if(vs[i].currentSrc&&vs[i].networkState===2)return true;}return false;}catch(e){return false;}})()
                    """#
                ) { [weak self] result, _ in
                    guard let self,
                          token == self.stallToken,
                          !self.playingSeen,
                          !self.dismantled,
                          !self.stallNotified
                    else { return }
                    let now = Date().timeIntervalSince(
                        self.loadStartedAt)
                    if (result as? Bool) == true {
                        DiaryStore.shared.add(
                            "网页播放已等\(Int(now))秒到"
                                + "线路超时，video 还在拉"
                                + "流，宽限4秒再看")
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 4
                        ) { [weak self] in
                            self?.fireStallProbe(
                                token: token)
                        }
                    } else {
                        self.notifyStalledInterface(
                            age: now)
                    }
                }
                return
            }
            notifyStalledInterface(age: age)
        }

        private func notifyStalledInterface(
            age: TimeInterval
        ) {
            guard !stallNotified, !playingSeen,
                  !dismantled else { return }
            stallNotified = true
            DiaryStore.shared.add(
                "内嵌网页播放\(Int(age))秒未开始播放，"
                    + "唤出顶栏给刷新/官方App出口")
            onLoading(false)
            onStalled()
        }

        private func runStallDiagnostics(
            token: Int, age: TimeInterval
        ) {
            // 卡点探针（197）：只记结构计数，
            // 不读页面文案/不回传内容——video
            // 几个、readyState、paused、播放
            // 钮可见几个、iframe 几个。腾讯
            // 不播时分得清无 video 没点起来、
            // 有 video 没数据、还是被藏边框
            // 藏掉，下轮不用猜
            let probeJS: String = Self.stallProbeJS
            webView?.evaluateJavaScript(
                probeJS
            ) { [weak self] (result: Any?, _: Error?) in
                guard let self,
                      token == self.stallToken,
                      let text = result as? String
                else { return }
                let platform: String =
                    self.target?.accountId ?? ""
                let routeName: String =
                    self.route.isEmpty ? "主" : self.route
                DiaryStore.shared.add(
                    "内嵌网页播放卡点探针：\(String(text.prefix(120))) 平台=\(platform) 路线=\(routeName)")
            }
            // 222 结构计数之外再抓官方文案：
            // video=0 到底是加密不支持还是付费墙，
            // 计数分不清，文案分得清
            probePageThen(timing: "\(Int(age))秒探针") {}
        }

        private func scheduleStallError(token: Int) {
            DispatchQueue.main.asyncAfter(
                deadline: DispatchTime.now() + 25
            ) { [self] in
                fireStallError(token: token)
            }
        }

        private func fireStallError(token: Int) {
            guard token == stallToken,
                  !playingSeen, !dismantled,
                  !stallErrorDone
            else { return }
            // 228 遮罩不许抢在切线判定前面：声明
            // 30 秒的线 25 秒就摆重试卡，等于超时
            // 只给了一半。遮罩时刻=max(25,超时+5)，
            // 20 秒线还是 25 秒，老节奏不变
            let due = max(25.0,
                          noVideoTimeoutSeconds + 5)
            let age = Date()
                .timeIntervalSince(loadStartedAt)
            if age < due - 0.3 {
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + max(0.5, due - age)
                ) { [self] in
                    fireStallError(token: token)
                }
                return
            }
            stallErrorDone = true
            guard !needsRelogin else { return }
            // 222 摆遮罩前先探：页内有官方报错/
            // 付费墙时遮罩降级成底部小出口（视图
            // 认 onOfficialError），证据和登录入口
            // 不被重试卡盖住；顶栏也唤出来
            probePageThen(timing: "25秒遮罩前") {
                [weak self] in
                guard let self, token == self.stallToken,
                      !self.playingSeen, !self.dismantled
                else { return }
                self.onLoading(false)
                if self.officialErrorSeen {
                    DiaryStore.shared.add(
                        "内嵌网页播放25秒未开始播放，"
                            + "页内有官方报错/付费墙，"
                            + "遮罩降级底部小出口 平台="
                            + (self.target?.accountId ?? ""))
                    self.onStalled()
                    self.onError(
                        "官方页面有提示（见页面原文），"
                            + "可重试或继续等待。")
                } else {
                    DiaryStore.shared.add(
                        "内嵌网页播放25秒未开始播放，"
                            + "摆重试/继续等待")
                    self.onError(
                        "页面长时间没有开始播放，"
                            + "可重试或继续等待。")
                }
            }
        }

        init(onLoading: @escaping (Bool) -> Void,
             onError: @escaping (String?) -> Void) {
            self.onLoading = onLoading
            self.onError = onError
        }

        /// 主框架导航域名收束（181）：只放行目标/
        /// 回退主机、本平台域、本平台 cookie 域
        /// 与常见登录域；广告/劫持跳转到陌生域
        /// 拦下留页内。子 frame 不收束（播放器/
        /// CDN iframe 域杂，拦了播不了），只拦
        /// 非 http(s) scheme 拉起外部 App。平台
        /// 域按当前账号收窄（cookie 隔离）：旧版
        /// 三家全放行+源声明 cookie 域照单全收，
        /// 腾讯页能主框架跳爱奇艺带会话串台
        private func mainFrameHostAllowed(
            _ host: String?
        ) -> Bool {
            guard let host = host?.lowercased(),
                  !host.isEmpty else { return false }
            var suffixes: [String] = []
            suffixes += ["alipay.com", "apple.com"]
            if let target {
                suffixes += WebStreamCapture.domains(
                    for: target.accountId)
                if let targetHost = target.url.host {
                    suffixes.append(targetHost.lowercased())
                }
                if let fallbackHost = target.fallbackURL?.host {
                    suffixes.append(fallbackHost.lowercased())
                }
                // 三平台只认与本平台求交后的声明
                // 域；通用单账号源声明域照认（无
                // 串平台问题，登录常跨域）
                if WebStreamCapture.domains(
                    for: target.accountId).isEmpty {
                    suffixes += target.cookieDomains.map {
                        $0.lowercased()
                            .trimmingCharacters(
                                in: CharacterSet(
                                    charactersIn: "."))
                    }
                } else {
                    suffixes += WebStreamCapture
                        .scopedCookieDomains(
                            target.cookieDomains,
                            accountId: target.accountId,
                            declaredOnly: true)
                }
                // 通用源（非三平台）：目标主机同注册
                // 域子站放行（登录/播放常跨子域），
                // 陌生域仍拦
                if !["tencent", "iqiyi", "youku"]
                    .contains(target.accountId),
                   let targetHost = target.url.host {
                    let labels = targetHost.lowercased()
                        .split(separator: ".")
                    if labels.count >= 2 {
                        suffixes.append(
                            labels.suffix(2)
                                .joined(separator: "."))
                    }
                }
            }
            return suffixes.contains {
                !$0.isEmpty
                    && (host == $0
                        || host.hasSuffix("." + $0))
            }
        }

        /// 页面内导航：scheme 只放行 http/https，
        /// 主框架再过域名收束；官方页拉起官方
        /// App 的自定义 scheme 一律拦下留在内嵌
        /// 页，用户想去官方 App 点顶部按钮
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let url = navigationAction.request.url
            let scheme = url?.scheme?.lowercased() ?? ""
            if scheme == "about" || scheme == "data"
                || scheme == "blob" {
                decisionHandler(.allow)
                return
            }
            if scheme == "http" || scheme == "https" {
                let isMainFrame = navigationAction
                    .targetFrame?.isMainFrame ?? true
                // 官方风控验证页（192 日记 #490 优酷
                // _____tmd_____/punish）：识别即停，
                // 不加载验证页、不再自动回退反复打，
                // 记 30 分钟冷却摆手动出口
                if isMainFrame, let url,
                   url.path.contains("_____tmd_____")
                    || url.path.contains("/punish") {
                    handlePunish(host: url.host)
                    decisionHandler(.cancel)
                    return
                }
                // 201 爱奇艺跳注册页：非用户点击
                // 主框架跳 passport/register/login
                // 且宿主不认为需重登 = 会话没认/
                // 当前线失败，不停在注册页干等。
                // 取消跳转切下一线；无线可切摆手
                // 动重试（重进页重注会话），不黑屏
                if isMainFrame, let url,
                   !needsRelogin, !playingSeen,
                   navigationAction.navigationType
                       != .linkActivated,
                   ["tencent", "iqiyi", "youku"]
                       .contains(target?.accountId ?? ""),
                   url.path.lowercased().contains(
                       "register")
                       || url.path.lowercased()
                           .contains("passport")
                       || (url.host?.lowercased()
                               .contains("passport")
                           ?? false) {
                    DiaryStore.shared.add(
                        "内嵌网页播放：跳注册/登录页"
                            + "判当前线失败切线 平台="
                            + (target?.accountId ?? ""))
                    if !tryNextLine(
                        webView,
                        token: "trialSegment",
                        reason: "跳注册页") {
                        pendingManualFallback = true
                        onLoading(false)
                        onStalled()
                        onError(
                            "官方未认登录状态，"
                                + "点重试重新进入，"
                                + "或打开官方 App。")
                    }
                    decisionHandler(.cancel)
                    return
                }
                if isMainFrame,
                   !mainFrameHostAllowed(url?.host) {
                    if !blockedSchemeLogged {
                        blockedSchemeLogged = true
                        DiaryStore.shared.add(
                            "内嵌网页播放：拦下主框架跳陌生域"
                                + "（\(url?.host ?? "?")），"
                                + "留在页内播放")
                        onBlockedScheme()
                    }
                    decisionHandler(.cancel)
                    return
                }
                decisionHandler(.allow)
                return
            }
            if !blockedSchemeLogged {
                blockedSchemeLogged = true
                DiaryStore.shared.add(
                    "内嵌网页播放：拦下页面拉起外部 App"
                        + "（scheme=\(scheme)），留在页内播放")
                // 只轻提示一次，不反复打扰播放
                onBlockedScheme()
            }
            decisionHandler(.cancel)
        }

        /// 回退冷却账本（192）：同模块+平台 10 分
        /// 钟内只自动回退官方页一次，跨集/跨进页
        /// 生效（落盘）；命中官方 punish 验证页记
        /// 30 分钟。冷却内不再自动打官方页，摆手
        /// 动重试出口，用户点重试才再打
        private var fallbackCooldownKey: String {
            (target?.moduleId ?? "") + "|"
                + (target?.accountId ?? route)
        }

        private func fallbackCoolingDown() -> Bool {
            let dict = UserDefaults.standard.dictionary(
                forKey: "webFallbackCooldown")
                as? [String: Double] ?? [:]
            guard let until = dict[fallbackCooldownKey]
            else { return false }
            return Date().timeIntervalSince1970 < until
        }

        private func markFallbackCooldown(
            seconds: TimeInterval
        ) {
            var dict = UserDefaults.standard.dictionary(
                forKey: "webFallbackCooldown")
                as? [String: Double] ?? [:]
            dict[fallbackCooldownKey] = Date()
                .timeIntervalSince1970 + seconds
            UserDefaults.standard.set(
                dict, forKey: "webFallbackCooldown")
        }

        /// 命中官方风控验证页（192/195）：停打、
        /// 记 30 分钟自动冷却，但不封死官方页——
        /// 置待手动回退，用户点重试可直达官方页，
        /// 自动路径绝不再打
        private func handlePunish(host: String?) {
            markFallbackCooldown(seconds: 1800)
            if fallbackURL != nil, !fallbackTried {
                pendingManualFallback = true
            }
            DiaryStore.shared.add(
                "内嵌网页播放：命中官方风控验证页"
                    + "（\(host ?? "?")），"
                    + "暂停自动重试 30 分钟，"
                    + "手动重试可直达官方页")
            onLoading(false)
            onStalled()
            onError(
                "官方验证拦截，已暂停自动重试，"
                    + "点重试打开官方页面，"
                    + "或稍后重试/打开官方 App。")
        }

        /// 主路线失败自动回退原官方播放页：导航
        /// 失败、主框架 HTTP>=400、官方错误页时
        /// 触发；只一次，回退页失败不再跳；192
        /// 跨进页冷却防反复打官方招风控，195
        /// 冷却只拦自动、手动重试直达官方页。
        /// embed 加载完无视频元素不再自动回退
        /// （195，见 didFinish 空白看守）
        @discardableResult
        private func tryFallback(
            _ webView: WKWebView, reason: String,
            fromWatchdog: Bool = false
        ) -> Bool {
            // 多线路优先（198）：HTTP/导航失败先
            // 按线路表切下一可播线，无线才原页回退
            if reason.hasPrefix("HTTP")
                || reason.contains("加载失败")
                || reason.contains("错误页") {
                if tryNextLine(
                    webView, token: "http>=400",
                    reason: reason) {
                    return true
                }
            }
            guard let fallback = fallbackURL,
                  !fallbackTried,
                  fromWatchdog || !mainRouteFinished,
                  webView.url != fallback
            else { return false }
            if fallbackCoolingDown() {
                // 195 冷却只拦自动回退，不封死官方
                // 页：置待手动回退，用户点重试直达
                pendingManualFallback = true
                DiaryStore.shared.add(
                    "内嵌网页播放：\(route.isEmpty ? "主" : route)"
                        + "路线\(reason)，回退冷却中不自动"
                        + "打官方页，手动重试可直达")
                onLoading(false)
                onStalled()
                onError(
                    "官方页面暂时不可用，点重试打开"
                        + "官方页面，或稍后重试/"
                        + "打开官方 App。")
                return false
            }
            guard autoLoadAllowed(manual: false)
            else { return false }
            fallbackTried = true
            pendingManualFallback = false
            markFallbackCooldown(seconds: 600)
            watchdogToken += 1
            resetCapture()
            autoplayInjected = false
            // 切页前停声防双声（181）
            stopAllMedia(in: webView)
            noteLoadStarted()
            DiaryStore.shared.add(
                "内嵌网页播放：\(route.isEmpty ? "主" : route)"
                    + "路线\(reason)，回退原官方播放页 "
                    + "\(fallback.host ?? "?")"
                    + "\(fallback.path)")
            onError(nil)
            onLoading(true)
            onFallback()
            markSwitchGrace()
            loadFallbackPage(webView, url: fallback)
            return true
        }

        /// 4xx/5xx 证据进日记（216）：实际地址只记
        /// host+path（查询串可能带令牌，整段不记），
        /// cookie 只记这条请求按浏览器口径真会带上
        /// 的条数和头字节估算，另记库总量作对照；名
        /// 和值一概不进日记。server 头只留短标识字符
        private func logHTTPFailureEvidence(
            _ http: HTTPURLResponse
        ) {
            guard let url = http.url, let target else { return }
            let location = (url.host ?? "?") + url.path
            let status = http.statusCode
            let rawServer = http.value(
                forHTTPHeaderField: "Server") ?? ""
            let server = String(rawServer.filter {
                $0.isLetter || $0.isNumber
                    || "./-_ ".contains($0)
            }.prefix(40))
            let moduleId = target.moduleId
            let platform = target.accountId
            let routeText = route.isEmpty ? "主" : route
            Task { @MainActor in
                let store = ModuleWebDataStore.store(
                    for: moduleId).httpCookieStore
                let all = await store.allCookies()
                let sent = WebCookieSlim.cookiesSent(
                    all, to: url)
                var line = "网页HTTP\(status)证据：平台="
                    + platform + " 路线=" + routeText
                    + " 地址=" + location
                line += " 本请求cookie\(sent.count)条"
                    + "/头约\(WebCookieSlim.headerBytes(sent))字节"
                line += " 库内共\(all.count)条"
                if !server.isEmpty {
                    line += " server=" + server
                }
                DiaryStore.shared.add(line)
            }
        }

        /// 主框架 HTTP 错误（embed 404/403 被拦）：
        /// WKNavigation 不算失败、会摆官方错误页，
        /// 这里拦下改走原页回退；子资源不看
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            // 重定向落 punish 验证页（192）：响应
            // 阶段拦下停打，记 30 分钟冷却
            if navigationResponse.isForMainFrame,
               let respURL = navigationResponse.response.url,
               respURL.path.contains("_____tmd_____")
                || respURL.path.contains("/punish") {
                handlePunish(host: respURL.host)
                decisionHandler(.cancel)
                return
            }
            // 216 主框架 4xx/5xx 先记证据再决定切不切
            // 线：腾讯原页恒 400，旧日记只有「HTTP
            // 400」四个字，实际地址、这条请求带了多
            // 大的 Cookie 头、哪台网关拒的全没有，超
            // 长头嫌疑一直坐实不了。没备线可切时同样
            // 记，证据不依赖切线条件
            if navigationResponse.isForMainFrame,
               let http = navigationResponse.response
                   as? HTTPURLResponse,
               http.statusCode >= 400 {
                logHTTPFailureEvidence(http)
            }
            if navigationResponse.isForMainFrame,
               let http = navigationResponse.response
                   as? HTTPURLResponse,
               http.statusCode >= 400,
               (fallbackURL != nil && !fallbackTried
                   && http.url != fallbackURL
                   && webView.url != fallbackURL)
                   || (target?.lines.contains {
                       $0.playable
                           && !triedLineURLs.contains(
                               $0.url.absoluteString)
                   } ?? false) {
                decisionHandler(.cancel)
                tryFallback(
                    webView,
                    reason: "HTTP \(http.statusCode)")
                return
            }
            decisionHandler(.allow)
        }

        /// target=_blank 新窗在当前页打开，不丢页
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https",
               mainFrameHostAllowed(url.host) {
                // 爱奇艺新窗按落点分形态（日记
                // #558）：旧版凡 iqiyi.com 一律切
                // 移动 UA，www 桌面页点出新窗就被
                // 打回 m 站形态、之后整页都是移动。
                // 现在路线传空串让主机说了算——www
                // 桌面、m 站移动，passport 等子域
                // 保持当前 UA（桌面页开登录窗不该
                // 中途换终端）
                if let target,
                   target.accountId == "iqiyi" {
                    if let userAgent = target
                        .iqiyiUserAgent(
                            route: "", url: url) {
                        currentUserAgent = userAgent
                        webView.customUserAgent = userAgent
                    }
                    logIqiyiPlannedShape(
                        "新窗", url: url, routeText: "")
                }
                applyLineShape(url: url, route: "")
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            didStartProvisionalNavigation navigation: WKNavigation!
        ) {
            onLoading(true)
        }

        /// 切线 hints 纠正（199）：切线/回退后
        /// 页面可能重定向改址，JS 线路表匹配
        /// 不上仍按初始线判定（embed→page 还
        /// 按 embed 安全模式）。宿主按切线状态
        /// 经 __lvguoSetLine 纠正 route/
        /// borderless，JS 随即重跑 applyCSS/
        /// tryPlay；仍在主线不干预
        private func applyHintsLineState(
            _ webView: WKWebView,
            retry: Bool = false
        ) {
            guard hasNativeHints,
                  let lineRoute = hintsLineRoute,
                  // route 白名单再验（199 核验）：
                  // 拼 JS 前只认三值，来源变化不破
                  ["embed", "lite", "page"]
                      .contains(lineRoute),
                  // 页内导航到平台外页面不强制旧
                  // 线判定（199 核验 P2）
                  let host = webView.url?.host?
                      .lowercased(),
                  WebStreamCapture.domains(
                      for: target?.accountId ?? "")
                      .contains(where: {
                          host == $0
                              || host.hasSuffix(
                                  "." + $0)
                      })
            else { return }
            let borderless = lineRoute == "embed"
            webView.evaluateJavaScript(
                "if(window.__lvguoSetLine)"
                    + "window.__lvguoSetLine('"
                    + lineRoute + "',"
                    + (borderless ? "true" : "false")
                    + ");",
                completionHandler: nil)
            // 延迟重试一次（199 核验 P1）：
            // didCommit 时 user script 可能未
            // 定义 SetLine、SPA 晚挂载也要对账；
            // 线状态已变/已拆除不重试
            if retry {
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 1.2
                ) { [weak self, weak webView] in
                    guard let self, let webView,
                          !self.dismantled,
                          self.hintsLineRoute
                              == lineRoute
                    else { return }
                    self.applyHintsLineState(webView)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            didCommit navigation: WKNavigation!
        ) {
            applyHintsLineState(webView)
        }

        func webView(
            _ webView: WKWebView,
            didFinish navigation: WKNavigation!
        ) {
            applyHintsLineState(webView, retry: true)
            onLoading(false)
            onError(nil)
            DiaryStore.shared.add(
                "内嵌网页播放页加载完成："
                    + "\(webView.url?.host ?? "?")"
                    + "\(webView.url?.path ?? "")")
            // 爱奇艺形态实测（日记 #558）：加载完
            // 成紧跟着读真落点/UA 形态/innerWidth，
            // 桌面页真加载没一行定性，不靠猜
            probeIqiyiLineShape(webView)
            scheduleDesktopLineProbes(webView)
            // 看守补装（202 腾讯不出画面）：页面
            // 加载完成却未播、且本轮看守已过期
            // （装载距今 >44 秒兜底已收工或从未
            // 装过），重新装一轮看守。SPA 页内
            // 跳转 didFinish 且看守在跑时不重装，
            // 不把 8/16/25 秒窗口无限推后
            if !playingSeen, !dismantled,
               Date().timeIntervalSince(loadStartedAt)
                   > 44 {
                DiaryStore.shared.add(
                    "网页播放看守补装 平台="
                        + (target?.accountId ?? ""))
                noteLoadStarted()
            }
            // 自动播放兜底只注入一次：SPA 多次
            // didFinish 叠 interval 会把用户暂停又
            // 抢播起来
            // 有 nativeHints 时播放由 hints 脚本管
            // （含用户暂停守卫），旧兜底不再叠加抢播
            // 官方错误页探针（181）：HTTP 200 的
            // 错误页 didFinish 算「加载完成」，旧版
            // 就此收工黑屏/白页无出口。2.5 秒后仍
            // 未播、无 video/iframe/密码框且正文
            // 命中错误文案才判错误页：有回退切原
            // 页，无回退唤顶栏+摆重试。登录/付费
            // 墙有密码框或无错误文案，不误判
            if !playingSeen, !needsRelogin {
                let probeToken = stallToken
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 2.5
                ) { [weak self, weak webView] in
                    guard let self, let webView,
                          probeToken == self.stallToken,
                          !self.playingSeen
                    else { return }
                    webView.evaluateJavaScript(
                        #"""
                        (function(){if(document.querySelector('video,iframe,input[type="password"]'))return 'ok';var t=((document.title||'')+' '+((document.body&&document.body.innerText)||'')).slice(0,2000);return /(404|403|页面不存在|访问受限|系统繁忙|播放失败|视频不存在|内容已下线|error|not found)/i.test(t)?'error':'ok';})()
                        """#
                    ) { result, _ in
                        guard probeToken == self.stallToken,
                              !self.playingSeen,
                              (result as? String) == "error"
                        else { return }
                        DiaryStore.shared.add(
                            "内嵌网页播放命中官方错误页，"
                                + "走回退/重试出口")
                        // 222 错误页原文先抓再回退，
                        // 且官方报错标记让重试遮罩降级
                        self.probeBeforeSwitchThen(
                            webView, timing: "官方错误页"
                        ) { [weak self] in
                            guard let self,
                                  probeToken
                                      == self.stallToken,
                                  !self.playingSeen,
                                  !self.dismantled
                            else { return }
                            if self.tryFallback(
                                webView, reason: "官方错误页",
                                fromWatchdog: true) {
                                return
                            }
                            self.onStalled()
                            self.onError(
                                "官方页面返回错误，"
                                    + "可重试或打开官方 App。")
                        }
                    }
                }
            }
            // embed/lite 空白看守（195 改口径）：
            // 加载完 15 秒仍无 video 元素不再自动
            // 回退官方页——无视频可能是慢启动/广告/
            // 播放器晚挂载，自动再打一次官方页等于
            // 同集双倍请求自己招风控（优酷 punish
            // 就是这么招来的）。只置待手动回退摆
            // 重试/继续等待，用户点重试才直达官方
            // 页。需重登时不看守（用户可能正在页
            // 内登录，不能中途摆错误盖登录页）
            if fallbackURL != nil, !fallbackTried,
               !mainRouteFinished, !needsRelogin,
               route == "embed" || route == "lite" {
                watchdogToken += 1
                let token = watchdogToken
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 15) { [weak self, weak webView] in
                    guard let self, let webView,
                          token == self.watchdogToken,
                          !self.fallbackTried,
                          !self.playingSeen
                    else { return }
                    // video 在嵌套 iframe 里也算有
                    // 播放器；密码框在场是登录页，
                    // 用户可能正在输入，绝不打扰
                    webView.evaluateJavaScript(
                        "!!document.querySelector("
                            + "'video,iframe,"
                            + "input[type=\"password\"]')"
                    ) { result, _ in
                        guard token == self.watchdogToken,
                              !self.fallbackTried,
                              !self.playingSeen,
                              (result as? Bool) == false
                        else { return }
                        self.pendingManualFallback = true
                        DiaryStore.shared.add(
                            "内嵌网页播放：\(self.route)"
                                + "路线加载后无视频元素，"
                                + "不自动回退招风控，"
                                + "摆手动重试直达官方页")
                        self.onLoading(false)
                        self.onStalled()
                        self.onError(
                            "播放器长时间没有出现，"
                                + "点重试打开官方页面，"
                                + "或继续等待。")
                    }
                }
            }
            if !fallbackTried {
                mainRouteFinished = true
            }
            // 196 回退官方页自动播：有 hints 时旧版
            // 只靠 hints 脚本，官方页重定向/选择器
            // 全 miss 就黑屏等点。回退页额外注入
            // 通用补播，截流照常等主流
            // 197 腾讯 page 主路线同理：官方页就
            // 是主路线、没走回退，旧门控
            // （!hasNativeHints||fallbackTried）
            // 把通用补播挡死，只剩 hints 一条路，
            // 选择器 miss 即黑屏。page/无路线官方
            // 页放行通用补播双路承接；embed/lite
            // 有 hints 不叠加（优酷 embed 能播、
            // 爱奇艺 lite 能播小段，不扰动现行
            // 路线，先保证能播）
            guard !needsRelogin,
                  !autoplayInjected,
                  !hasNativeHints || fallbackTried
                    || (route != "embed"
                        && route != "lite")
            else { return }
            autoplayInjected = true
            // 自动播放兜底：官方页播放器就绪后补
            // play（已在播则无害），无 video 时点
            // 通用播放钮（腾讯官方页点了才创建
            // video），同源 iframe 内 video 一并
            // 找；用户暂停即停不抢播，20 秒封顶
            let script = """
            (function(){var n=0,was=false,clicks=0;\
            var stopped=false,seen=false;\
            document.addEventListener('pause',\
            function(e){var v=e.target;\
            if(was||(v&&v.currentTime>0))\
            stopped=true;},true);\
            function bestVideo(){\
            var best=null,area=-1;\
            function scan(doc){try{\
            doc.querySelectorAll('video')\
            .forEach(function(v){\
            var r=v.getBoundingClientRect();\
            var a=r.width*r.height;\
            if(a>area){area=a;best=v;}});\
            }catch(e){}}\
            scan(document);\
            if(!best){document\
            .querySelectorAll('iframe')\
            .forEach(function(fr){try{\
            if(fr.contentDocument)\
            scan(fr.contentDocument);\
            }catch(e){}});}\
            return best;}\
            var t=setInterval(function(){\
            if(stopped){clearInterval(t);return;}\
            if(++n>40){clearInterval(t);return;}\
            if(/login|passport|pay/.test(\
            location.pathname)\
            ||document.querySelector(\
            'input[type="password"]')){\
            clearInterval(t);return;}\
            var best=bestVideo();\
            if(!best){\
            if(!window.__lvguoNativeHints\
            &&clicks<6&&n%3===1){\
            var cands=document.querySelectorAll(\
            '.txp_btn_play,[class*="btn_play"],'\
            +'[class*="play_btn"],'\
            +'[class*="play-btn"],'\
            +'[class*="playBtn"],'\
            +'[aria-label*="播放"]');\
            for(var i=0;i<cands.length;i++){\
            var el=cands[i];\
            var r=el.getBoundingClientRect();\
            var tx=((el.textContent||'')\
            .slice(0,60))+' '\
            +String(el.getAttribute\
            &&el.getAttribute('aria-label')||'')\
            +' '+String(el.getAttribute\
            &&el.getAttribute('title')||'');\
            var st=getComputedStyle(el);\
            if(r.width>0&&r.height>0\
            &&r.width<=420&&r.height<=420\
            &&st.display!=='none'\
            &&st.visibility!=='hidden'\
            &&!/开通|登录|试看|会员|打开App|下载/\
            .test(tx)){\
            clicks++;try{el.click();}catch(e){}\
            break;}}}\
            return;}\
            if(!seen){seen=true;\
            if(best.paused&&best.currentTime>1){\
            clearInterval(t);return;}}\
            if(!best.paused&&!best.ended){was=true;}\
            if(was&&best.paused){\
            clearInterval(t);return;}\
            if(location.hostname==='v.qq.com'\
            &&!best.currentSrc\
            &&!best.getAttribute('src'))return;\
            try{var p=best.play();\
            if(p&&p.catch){p.catch(function(){});}}\
            catch(e){}},500);})();
            """
            webView.evaluateJavaScript(
                script, completionHandler: nil)
        }

        /// WebContent 进程终止恢复（229 重写，
        /// 191 #487 的兜底长大了）：旧版只恢复一
        /// 次、不保位置、日记几乎没记，228 真机拖
        /// 到 14:40 后无声黑屏就是这么收场的。现
        /// 日记带全现场（第几次/平台/线路/终止前
        /// 位置时长/本轮已播/距最近 seek），先
        /// flushProgress 把进度落盘；seek 还没确
        /// 认且 30 秒内死的，恢复目标认 seek 目
        /// 标。退避按间隔：两分钟内第二次不自动
        /// 重载防循环，给出口并写明进度保存到几
        /// 秒；隔开的自动恢复同页（播过正片不切
        /// 回退线折腾），正片重新确认后跳回
        func webViewWebContentProcessDidTerminate(
            _ webView: WKWebView
        ) {
            terminationCount += 1
            let now = Date()
            let seekText: String
            if let lastSeekAt {
                seekText = "距seek"
                    + "\(Int(now.timeIntervalSince(lastSeekAt)))秒"
                    + "(目标\(safeSecondsInt(lastSeekTarget))秒,"
                    + (lastSeekConfirmed
                       ? "已确认)" : "未确认)")
            } else {
                seekText = "本轮无seek"
            }
            let playedText = playingSince.map {
                "本轮已播\(Int(now.timeIntervalSince($0)))秒"
            } ?? "本轮未起播"
            var line: String =
                "内嵌网页播放 WebContent 进程终止"
            line += " 第\(terminationCount)次"
            line += " 平台=" + (target?.accountId ?? "")
            line += " 线路=" + lineDisplayName
            line += " 路线=" + (route.isEmpty ? "主" : route)
            line += " 终止前位置"
                + "\(safeSecondsInt(captureWebPosition))秒"
            line += " 时长"
                + "\(safeSecondsInt(captureWebDuration))秒"
            line += " " + playedText
            line += " " + seekText
            DiaryStore.shared.add(line)
            flushProgress()
            let seekPendingRecent = !lastSeekConfirmed
                && (lastSeekAt.map {
                    now.timeIntervalSince($0) < 30
                } ?? false)
                && lastSeekTarget > 5
            let recoveryPos = seekPendingRecent
                ? lastSeekTarget : captureWebPosition
            if recoveryPos > 5,
               captureWebDuration > 100 {
                pendingRecoveryPos = recoveryPos
            }
            let tooSoon = lastTerminationAt.map {
                now.timeIntervalSince($0) < 120
            } ?? false
            lastTerminationAt = now
            guard !dismantled else { return }
            if tooSoon {
                DiaryStore.shared.add(
                    "WebContent 两分钟内第"
                        + "\(terminationCount)次终止，"
                        + "不自动重载防循环；进度已保存到"
                        + "\(safeSecondsInt(recoveryPos))秒，"
                        + "手动重试会跳回")
                onLoading(false)
                onStalled()
                onError(
                    "官方播放页连续异常退出，进度已保存到"
                        + "\(safeSecondsInt(recoveryPos))秒，"
                        + "点重试会跳回，也可以打开官方 App。")
                return
            }
            // 没播起来就死的才走回退线（191 老路）；
            // 播过正片的原地重载，换线只会把会话/
            // 画质/位置全折腾一遍
            if captureWebPosition <= 5,
               tryFallback(
                   webView, reason: "WebContent进程终止",
                   fromWatchdog: true) {
                return
            }
            autoplayInjected = false
            progressLogged = false
            controlStateLogged = false
            resetCapture()
            noteLoadStarted()
            DiaryStore.shared.add(
                "WebContent 自动恢复：重载当前页"
                    + (pendingRecoveryPos.map {
                        "，正片确认后跳回"
                            + "\(safeSecondsInt($0))秒"
                    } ?? "，无待恢复位置"))
            onError(nil)
            onLoading(true)
            if webView.url != nil {
                webView.reload()
            } else if let target {
                webView.load(URLRequest(url: target.url))
            }
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            // 帧框加载已中断（195 腾讯截图）：cancelled
            // 是导航被新导航/拦截取代，不是真失败，
            // 不摆错误页、不自动回退打官方页；真卡住
            // 由 16/25 秒看守给出口（与 provisional
            // 同口径，旧版只 provisional 认 cancelled）
            if isInterruptionError(error) {
                // 212 切线宽限内中断不判失败；
                // cancelled 任何时候都不判
                let nsError = error as NSError
                if nsError.code
                    == NSURLErrorCancelled
                    || Date() < switchGraceUntil {
                    DiaryStore.shared.add(
                        "内嵌网页播放页加载中断，"
                            + "不判失败不回退"
                            + "（\(nsError.domain)"
                            + " \(nsError.code)）")
                    return
                }
            }
            if tryFallback(webView, reason: "加载失败") {
                return
            }
            onLoading(false)
            onError(error.localizedDescription)
            DiaryStore.shared.add(
                "内嵌网页播放页加载失败："
                    + error.localizedDescription)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            // 被拦的深链跳转也会走到这里（cancelled），
            // 不是真失败，不摆错误页
            if isInterruptionError(error) {
                let nsError = error as NSError
                if nsError.code
                    == NSURLErrorCancelled
                    || Date() < switchGraceUntil {
                    DiaryStore.shared.add(
                        "内嵌网页播放页初始加载中断，"
                            + "不判失败不回退"
                            + "（\(nsError.domain)"
                            + " \(nsError.code)）")
                    return
                }
            }
            if tryFallback(webView, reason: "初始加载失败") {
                return
            }
            onLoading(false)
            onError(error.localizedDescription)
            DiaryStore.shared.add(
                "内嵌网页播放页加载失败（初始）："
                    + error.localizedDescription)
        }
    }
}
