import AVKit
import MediaPlayer
import Network
import SwiftUI
import UIKit

// MARK: - 画中画桥

/// AVPictureInPictureController 的状态桥：控制器挂在
/// AVPlayerLayer 上（不再用 AVPlayerViewController 的自带
/// 控件——双控件层叠加正是旧版左上角控键重叠的原因）。
final class PiPBridge: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    var controller: AVPictureInPictureController?
    @Published var isPossible = false
    @Published var isActive = false
    /// 点小窗窗口回 App 标记（2.3.0，症状 2，与软件
    /// 内核桥同口径）：restore 代理先于 didStop 到达，
    /// 托管方凭此区分「回 App」与「点 X 关闭」
    var restoreRequested = false
    var onStopped: (() -> Void)?
    /// 手动启动失败/无响应时回调页面 toast（修复轮 13，
    /// 与软件内核桥对齐）；后台自动兜底的失败不回调
    var onFailed: ((String) -> Void)?
    /// 手动启动时控制器还不可用、且引擎能换直连条目时
    /// 的准备钩子（修复轮 16）：由播放页接引擎的
    /// switchToDirectAssetForPiP；换完经 pipDirectAssetReady
    /// 或 possible 的 KVO 翻真回到补启动
    var onNeedsDirectAsset: (() -> Void)?
    /// 已请求准备、等 possible 翻真后补启动（修复轮 16）
    private var pendingStart = false
    /// 待启动的 manual 标记：补启时按原请求口径，
    /// 不把自动启动误报成手动失败 toast
    private var pendingStartManual = false
    /// 启动请求在途（应用内小窗）：离场启动小窗时
    /// isActive 还没翻真，托管/拆除守门须把在途也算
    /// 「小窗进行中」，否则页面拆除会把刚启动的窗拆掉
    private var startRequestInFlight = false
    var isActiveOrStarting: Bool {
        isActive || pendingStart || startRequestInFlight
            || sceneDeferredStartManual != nil
    }
    private var pendingWatchdog: DispatchWorkItem?
    private var possibleObservation: NSKeyValueObservation?
    private var startWatchdog: DispatchWorkItem?
    private var lastStartManual = false
    /// 本次成窗是否用户手动点小窗按钮：播放页前台
    /// 收窗守卫凭此放行手动窗（用户点了就是要浮窗，
    /// 随后离场托管），非手动窗在播放页前台成窗即收
    var lastStartWasManual: Bool { lastStartManual }
    /// 场景未激活挂起的启动请求（2.2.10）：启动瞬间
    /// 场景不在 ForegroundActive 时不硬调系统启动
    /// （必被 AVKitErrorDomain -1001 拒绝），挂起等
    /// 场景回激活后补启一次；补启标记防二次挂起，
    /// 再失败走既有降级（播放不暂停、后台音频续播）
    private var sceneDeferredStartManual: Bool?
    private var sceneActivationObserver: NSObjectProtocol?
    private var sceneRetryInFlight = false
    /// 补启代次取样（2.2.16）：播放页注入，返回引擎
    /// 的装载+恢复接管合成代次；登记挂起时记下当时
    /// 值，补启触发时若已推进，说明期间引擎已被页
    /// 内恢复接管，本次补启作废（与软件内核桥同口径）
    var deferredGenerationProvider: (() -> Int)?
    private var sceneDeferredGeneration: Int?
    /// 页内表面宿主视图（2.2.16）：PlayerLayerView 在
    /// make/update 时注入——补启触发时它已入窗 =
    /// 用户正看着播放页（页内表面已呈上），此时把
    /// 小窗拉起来只会让页面盖上黑底占位层（诊断
    /// §3.1），补启作废
    weak var hostView: UIView?
    /// 切后台自动进小窗（修复轮 12）：由播放页按「自动
    /// 画中画」设置同步。标准链路是控制器上的
    /// canStartPictureInPictureAutomaticallyFromInline——
    /// 系统在退后台的转场中替我们启动；旧版只有
    /// scenePhase 到 .background 后手动 start 一条路，
    /// 那时 App 已挂起、调用常落空（真机反馈「划到
    /// 后台不自动变小窗」）。手动路保留作兜底。
    var autoStartEnabled = false {
        didSet {
            // 227 崩溃修：后台赋值时捕获新值投主
            // 队列，不在后台直摸控制器（Pegasus
            // 队列断言）；捕获值而非重读属性，连续
            // 两次赋值也不会把先到的改成后到的
            let value = autoStartEnabled
            if Thread.isMainThread {
                controller?
                    .canStartPictureInPictureAutomaticallyFromInline
                    = value
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.controller?
                        .canStartPictureInPictureAutomaticallyFromInline
                        = value
                }
            }
        }
    }
    /// 退休的旧控制器（227，照软件桥退休池）：
    /// 拆除/换层时摘 delegate 后连 KVO 一起进
    /// 池、2 秒后再放。旧版 teardown 当场
    /// controller=nil，系统对旧控制器的评估/
    /// 停止回调可能仍在途，立即释放会让回调落
    /// 到已释放对象上——226 回网页后 SIGTRAP
    /// 的另一半。软件桥滞留 15 秒是为等新控制
    /// 器评估，系统桥拆除后没有新控制器要等，
    /// 2 秒够在途回调落地
    private var retiredControllers:
        [(controller: AVPictureInPictureController,
          observation: NSKeyValueObservation?)] = []
    private var retireReleaseWork: DispatchWorkItem?

    /// 旧控制器进退休池（主线程调用）：先摘自
    /// 动启动与 delegate（桥不再收旧控制器的回
    /// 调），控制器本体与 KVO 续命 2 秒
    private func retireCurrentController(
        reason: String
    ) {
        guard let old = controller else { return }
        old.canStartPictureInPictureAutomaticallyFromInline
            = false
        old.delegate = nil
        retiredControllers.append(
            (controller: old,
             observation: possibleObservation))
        controller = nil
        possibleObservation = nil
        DiaryStore.shared.add(
            "系统内核小窗：控制器进退休池（\(reason)，"
                + "摘 delegate，2 秒后放，池内 "
                + "\(retiredControllers.count) 只）")
        retireReleaseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  !self.retiredControllers.isEmpty
            else { return }
            let count = self.retiredControllers.count
            self.retiredControllers.removeAll()
            self.retireReleaseWork = nil
            DiaryStore.shared.add(
                "系统内核小窗：已释放 \(count) 只"
                    + "退休控制器（2 秒到时）")
        }
        retireReleaseWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 2, execute: work)
    }

    func attach(to layer: AVPlayerLayer) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.attach(to: layer)
            }
            return
        }
        if controller?.playerLayer === layer { return }
        // 换层重建先退休旧控制器（227）：旧版直
        // 接覆盖 controller，旧控制器当场释放，
        // 在途系统回调无处落地
        retireCurrentController(reason: "换层重建")
        guard let created = AVPictureInPictureController(playerLayer: layer) else {
            return
        }
        created.delegate = self
        created.canStartPictureInPictureAutomaticallyFromInline
            = autoStartEnabled
        controller = created
        possibleObservation = created.observe(
            \AVPictureInPictureController.isPictureInPicturePossible,
            options: [.initial, .new]
        ) { [weak self] controller, _ in
            DispatchQueue.main.async {
                guard let self, controller === self.controller
                else { return }
                let value = controller.isPictureInPicturePossible
                guard value != self.isPossible else { return }
                self.isPossible = value
                DiaryStore.shared.add("系统内核小窗 possible 变为 \(value)")
                // 换直连后等启动的一次性补启动（修复轮 16）
                if value { self.startPendingIfNeeded() }
            }
        }
        isPossible = created.isPictureInPicturePossible
        DiaryStore.shared.add(
            "系统内核小窗桥已接管控制器"
                + "（supported=\(AVPictureInPictureController.isPictureInPictureSupported())"
                + " possible=\(isPossible)）"
        )
    }

    func start() { start(manual: true) }

    /// 场景是否前台激活：AVKit 只在场景
    /// ForegroundActive 时接受 startPictureInPicture，
    /// 其余时刻调用直接被拒（见 isSceneActivationStartError）
    static func sceneIsForegroundActive() -> Bool {
        UIApplication.shared.connectedScenes.contains {
            $0.activationState == .foregroundActive
        }
    }

    /// 是否为「场景未激活」这一种启动失败：
    /// AVKitErrorDomain -1001，系统原话 reason 明示
    /// 场景 activation state 非 ForegroundActive
    /// （2.2.8 真机日记 #19 实证）。软件内核桥共用
    /// 此判定，两条小窗路径同口径
    static func isSceneActivationStartError(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == "AVKitErrorDomain"
            && nsError.code == -1001
    }

    /// 场景未激活挂起（2.2.10）：登记本次启动请求，
    /// 场景回 ForegroundActive（UIScene.didActivate
    /// 通知）后自动补启一次——《后台播放标准》「自
    /// 动小窗出不来要重试一次」的场景版落点。挂起
    /// 与补启各落一行日记
    private func deferStartUntilSceneActive(manual: Bool) {
        sceneDeferredStartManual = manual
        // 补启校验快照（2.2.16）：记下登记这一刻的引
        // 擎代次，触发时对照（与软件内核桥同口径）
        sceneDeferredGeneration = deferredGenerationProvider?()
        DiaryStore.shared.add(
            "系统内核小窗启动挂起：场景未激活，待回前台激活后补启")
        guard sceneActivationObserver == nil else { return }
        sceneActivationObserver = NotificationCenter.default
            .addObserver(
                forName: UIScene.didActivateNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                guard let self,
                      let manual = self.sceneDeferredStartManual
                else { return }
                self.clearSceneDeferredStart()
                // 补启作废校验（2.2.16）：页面已回前台
                // 且引擎已被页内恢复接管（恢复/装载代
                // 次已推进，或宿主视图已入窗呈上）时，
                // 本次补启是退后台周期的过期登记——作
                // 废不启，不与页内恢复并发。合法补启
                // （页面尚未接管、宿主未入窗）不受影
                // 响，既有「重试一次」口径原样
                if self.deferredStartIsStale {
                    DiaryStore.shared.add(
                        "系统内核小窗启动补启作废：页面已回前台"
                            + "且引擎已被页内恢复接管，不与页内恢复并发")
                    return
                }
                self.sceneRetryInFlight = true
                DiaryStore.shared.add(
                    "系统内核小窗启动补启：场景已回前台激活，补启一次")
                self.start(manual: manual)
            }
    }

    /// 挂起补启是否已过期（2.2.16）：登记后引擎代次
    /// 被页内恢复推进、或宿主视图已入窗呈上，任一
    /// 成立即过期。代次取样未注入（旧接线）时只看
    /// 宿主入窗一项
    private var deferredStartIsStale: Bool {
        if let provider = deferredGenerationProvider,
           let atDefer = sceneDeferredGeneration,
           provider() != atDefer {
            return true
        }
        return hostView?.window != nil
    }

    /// 作废挂起登记（启动成功/停止/拆除时调用）：
    /// 注销场景观察，防已过时的补启在页面已退出
    /// 后迟到触发
    private func clearSceneDeferredStart() {
        sceneDeferredStartManual = nil
        sceneDeferredGeneration = nil
        if let observer = sceneActivationObserver {
            NotificationCenter.default.removeObserver(observer)
            sceneActivationObserver = nil
        }
    }

    /// 启动小窗（修复轮 13，与软件内核桥同一口径）：
    /// possible 为 false 也照样调系统启动，成败由
    /// delegate 回调与 2.5 秒看门狗兜底；手动启动
    /// 失败/无响应才经 onFailed 给页面 toast
    func start(manual: Bool) {
        // 新会话复位回 App 标记（2.3.0，症状 2）：上一
        // 次点窗回 App 的标记只属于上一只小窗
        restoreRequested = false
        guard let controller else {
            DiaryStore.shared.add("系统内核小窗启动请求但控制器未就绪")
            if manual { onFailed?("小窗暂不可用") }
            return
        }
        // 场景预检（2.2.10）：场景不在 ForegroundActive
        // 时硬调必被 AVKit 以 -1001 拒绝——不调，挂起
        // 待回激活后补启一次；补启时仍未激活则不再挂
        // 起，按既有降级收尾（只记日记/手动才 toast，
        // 播放不暂停）
        if !Self.sceneIsForegroundActive() {
            if sceneRetryInFlight {
                sceneRetryInFlight = false
                DiaryStore.shared.add(
                    "系统内核小窗补启时场景仍未激活，放弃本次启动（声音继续播）")
                if manual { onFailed?("小窗暂不可用") }
                return
            }
            lastStartManual = manual
            deferStartUntilSceneActive(manual: manual)
            return
        }
        lastStartManual = manual
        startRequestInFlight = true
        DiaryStore.shared.add(
            "系统内核小窗启动请求（manual=\(manual) possible=\(isPossible)）")
        controller.startPictureInPicture()
        startWatchdog?.cancel()
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, !self.isActive else { return }
            self.sceneRetryInFlight = false
            self.startRequestInFlight = false
            DiaryStore.shared.add(
                "系统内核小窗启动 2.5 秒无响应（possible=\(self.isPossible)）")
            if self.lastStartManual {
                self.onFailed?("小窗暂不可用")
            }
        }
        startWatchdog = watchdog
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 2.5, execute: watchdog)
    }

    /// 等 possible 翻真后补启动（修复轮 16）：直连条目
    /// 就绪回调与 possible 的 KVO 两条路都汇到这里，
    /// 只消费一次
    private func startPendingIfNeeded() {
        guard pendingStart, isPossible, !isActive else { return }
        pendingStart = false
        pendingWatchdog?.cancel()
        pendingWatchdog = nil
        start(manual: pendingStartManual)
    }

    /// 手动启动但当前不可用（修复轮 16）：资源代理的
    /// 自定义 scheme 条目小窗恒不可用，先让引擎换直连
    /// 条目，possible 翻真后自动补启动；仍不可用则按
    /// 手动失败给页面 toast，绝不静默无反应。等待看门
    /// 狗 3 秒 → 6 秒（修复轮 17）：慢 CDN 上直连条目
    /// 3 秒内没就绪/possible 没翻真时，旧版会把
    /// pendingStart 清掉，之后条目就绪也不再补启、用户
    /// 必须再点一次（诊断报告 §1.3 次级缺陷）；条目
    /// 就绪回调（pipDirectAssetReady）与 possible 的
    /// KVO 两路都会汇到 startPendingIfNeeded 补启
    func startWithAssetPreparation() {
        if isPossible {
            start(manual: true)
            return
        }
        guard let onNeedsDirectAsset else {
            start(manual: true)
            return
        }
        lastStartManual = true
        pendingStart = true
        pendingStartManual = true
        DiaryStore.shared.add("系统内核小窗：先换直连条目再启动")
        onNeedsDirectAsset()
        pendingWatchdog?.cancel()
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, self.pendingStart, !self.isActive
            else { return }
            self.pendingStart = false
            self.startRequestInFlight = false
            DiaryStore.shared.add("系统内核小窗：换直连后 6 秒仍不可用")
            self.onFailed?("小窗暂不可用")
        }
        pendingWatchdog = watchdog
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 6, execute: watchdog)
    }

    /// 引擎侧直连条目已就绪（修复轮 16）：possible
    /// 已翻真就立即补启动，否则等 KVO 那条路
    func pipDirectAssetReady() {
        startPendingIfNeeded()
    }

    func stop() {
        // 主线程守卫（227 崩溃修）：终局失败/恢
        // 复链可能在后台任务里调进来，控制器只
        // 许主线程摸。强捕获 self 到主队列执行
        // 完为止，桥中途被页释放也停得掉
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.stop() }
            return
        }
        DiaryStore.shared.add("系统内核小窗停止请求")
        startRequestInFlight = false
        pendingStart = false
        pendingWatchdog?.cancel()
        pendingWatchdog = nil
        clearSceneDeferredStart()
        sceneRetryInFlight = false
        // isActive 同步复位（2.3.0，症状 1 H2，与软件
        // 内核桥同口径）：不等 didStop 回来兜底。启动
        // 看门狗一并取消，否则复位后它会把已停的启动
        // 误判为「2.5 秒无响应」弹 toast
        if isActive {
            isActive = false
        }
        startWatchdog?.cancel()
        startWatchdog = nil
        controller?.stopPictureInPicture()
    }

    /// 拆除编排（修复轮 15，返回闪退候选 3）：播放页
    /// 退出时先于引擎/图层销毁执行——清 delegate、
    /// 放控制器、失效 KVO，避免控制器在其图层已脱窗、
    /// 播放器正在释放的窗口期被系统回调。小窗进行中
    /// 不拆（引擎与桥由 PlaybackKeepAlive 托管续命）
    func teardown() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.teardown() }
            return
        }
        DiaryStore.shared.add(
            "系统内核小窗 teardown：控制器="
                + (controller == nil ? "空" : "在")
                + " · 小窗进行中=\(isActiveOrStarting)"
                + "（227 崩溃取证）")
        guard !isActiveOrStarting else { return }
        startWatchdog?.cancel()
        startWatchdog = nil
        // 场景挂起补启一并作废（2.2.10）
        clearSceneDeferredStart()
        sceneRetryInFlight = false
        // 待补启动一并作废（修复轮 16）
        pendingWatchdog?.cancel()
        pendingWatchdog = nil
        pendingStart = false
        // 延迟释放（227，照软件桥退休池）：摘自
        // 动小窗标志与 delegate 后进池 2 秒再放
        // ——标志还开着会在非播放界面退后台时被
        // 系统拿去自动进小窗（小窗规则：只限播
        // 放界面），当场释放则在途系统回调落到
        // 已释放对象上
        retireCurrentController(reason: "播放页拆除")
        possibleObservation = nil
        isPossible = false
    }

    /// 拆除时摘自动小窗标志（227，与软件桥同
    /// 口径补齐）：只摘控制器上的标志、不动
    /// autoStartEnabled 属性。主线程守卫同 stop
    func disableAutoStartForTeardown() {
        if !Thread.isMainThread {
            DispatchQueue.main.async {
                self.disableAutoStartForTeardown()
            }
            return
        }
        controller?.canStartPictureInPictureAutomaticallyFromInline
            = false
    }

    func pictureInPictureControllerWillStartPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        guard controller === self.controller else { return }
        // 无桥发出的在途请求 = 系统自动小窗自行启动：
        // 清上次手动残值（与软件桥同口径），播放页前
        // 台收窗守卫才不会把自动窗误认手动放行遮挡
        if !startRequestInFlight, !pendingStart {
            lastStartManual = false
        }
        DiaryStore.shared.add("系统内核小窗即将开始")
    }

    func pictureInPictureControllerDidStartPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        guard controller === self.controller else { return }
        startWatchdog?.cancel()
        // 场景挂起补启已达成或已无意义，一并作废（2.2.10）
        clearSceneDeferredStart()
        sceneRetryInFlight = false
        // 待补启动已达成，清掉其看门狗（修复轮 16）
        pendingWatchdog?.cancel()
        pendingWatchdog = nil
        pendingStart = false
        startRequestInFlight = false
        isActive = true
        DiaryStore.shared.add("系统内核小窗已开始")
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        guard controller === self.controller else { return }
        startWatchdog?.cancel()
        startRequestInFlight = false
        isActive = false
        DiaryStore.shared.add("系统内核小窗已关闭")
        onStopped?()
    }

    /// 点小窗窗口回 App（2.3.0，症状 2）：此前系统内
    /// 核桥根本没有实现本代理，点窗回 App 全靠默认行
    /// 为。记下标记供托管方区分「回 App」与「点 X 关
    /// 闭」：回 App 时保持播放意图交前台接管，不静默
    /// 暂停。播放页仍在时恢复走既有的 scenePhase/小
    /// 窗落定触发点（已补 .failed 分支与延迟复查重试），
    /// 这里不另起恢复、不抢跑
    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler
            completionHandler: @escaping (Bool) -> Void
    ) {
        guard controller === self.controller else {
            completionHandler(false)
            return
        }
        restoreRequested = true
        DiaryStore.shared.add(
            "系统内核小窗请求恢复界面（点小窗窗口回 App）")
        completionHandler(true)
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        guard controller === self.controller else { return }
        startWatchdog?.cancel()
        let nsError = error as NSError
        DiaryStore.shared.add(
            "系统内核小窗启动失败：\(error.localizedDescription)"
                + "（\(nsError.domain) \(nsError.code)）"
        )
        // 场景未激活的 -1001（2.2.10）：预检与调用之
        // 间场景刚离开 ForegroundActive 的竞态——不
        // 算终局失败，挂起待回激活后补启一次；补启
        // 再失败才走下方既有降级（手动才 toast，播
        // 放不暂停）
        if Self.isSceneActivationStartError(error),
           !sceneRetryInFlight {
            deferStartUntilSceneActive(manual: lastStartManual)
            return
        }
        sceneRetryInFlight = false
        startRequestInFlight = false
        pendingStart = false
        if lastStartManual {
            onFailed?("小窗启动失败，请重试")
        }
    }
}

/// 画中画进行中退出播放页时，引擎由它托管续命（对齐 Flutter
/// 版 PiP 激活后页面 pop、PlaybackHost 接管会话的行为）；
/// 画中画关闭后自动暂停并释放。
final class PlaybackKeepAlive {
    static let shared = PlaybackKeepAlive()
    /// 在屏播放页计数：旧页离场时若已有新播放页在
    /// 屏（换页/续播打开新页后旧页才 onDisappear），
    /// 旧页不许再启动/托管小窗浮到新播放页上遮挡
    private(set) var playerOnScreenCount = 0
    func notePlayerAppeared() { playerOnScreenCount += 1 }
    @discardableResult
    func notePlayerDisappeared() -> Int {
        playerOnScreenCount = max(0, playerOnScreenCount - 1)
        return playerOnScreenCount
    }
    private var engine: PlaybackEngine?
    private var bridge: PiPBridge?
    private var softwareEngine: PlaybackEngine?
    private var softwareBridge: SoftwarePiPBridge?
    /// 托管小窗的灵动岛管理器（181）：页面离场
    /// 时岛不随页收（陪小窗存续），但小窗被点 X
    /// 关闭后旧版无人收岛——灵动岛/锁屏正在
    /// 播放/远程命令残留。托管方持有并在关窗
    /// 终局时 end()
    private var activityManager: PlaybackActivityManager?
    /// 首页播放触发的退小窗在途标记：停窗后 didStop
    /// 回来前首页可能连续激活多次，只退一次；adopt
    /// 新托管时复位
    private var homeRetireInFlight = false

    /// 回到播放界面即刻收窗（应用内小窗规则）：新播
    /// 放页出现时，旧页托管的小窗（非本页两桥）立即
    /// 停止，续播交本页；本页自己的桥由页面 onAppear
    /// 收，不在这里误停
    func stopAdoptedPiPForPlayerReturn(
        excludingSystem: PiPBridge,
        excludingSoftware: SoftwarePiPBridge
    ) {
        // 本页桥先从托管收回（小窗返回播放界面不能
        // 直接播放的根因）：离场时 adopt 给桥挂的
        // onStopped 只认 restoreRequested，应用内返回
        // 播放页收窗不走 restore 代理，didStop 回来
        // 就被当成点 X 关闭、把引擎 pause 掉；随后
        // 页内续播检查见 isPaused 为真全部跳过，用户
        // 必须手动点播放。返回播放页即本页重新接管：
        // 清关闭回调、放托管引用（看守凭身份守门自
        // 行退出），收窗只关窗、不暂停，续播交页内
        // resumeCheck/延迟复查。调用方 stop 本页桥与
        // 本函数同在主线程同步栈内，didStop 不会插
        // 队抢先。未被托管时清掉的也是上次托管残留
        // 的过期回调，同样不该再暂停本页引擎
        if bridge === excludingSystem {
            DiaryStore.shared.add(
                "回到播放界面：本页小窗从托管收回，收窗不暂停")
            engine?.pictureInPictureActive = false
            engine = nil
            bridge = nil
            activityManager = nil
            handoverWatch?.cancel()
            homeRetireInFlight = false
        }
        excludingSystem.onStopped = nil
        if softwareBridge === excludingSoftware {
            DiaryStore.shared.add(
                "回到播放界面：本页小窗从托管收回，收窗不暂停（软件内核）")
            softwareEngine?.pictureInPictureActive = false
            softwareEngine = nil
            softwareBridge = nil
            activityManager = nil
            handoverWatch?.cancel()
            homeRetireInFlight = false
        }
        excludingSoftware.onStopped = nil
        if let bridge, bridge !== excludingSystem,
           bridge.isActiveOrStarting {
            DiaryStore.shared.add(
                "回到播放界面：收起旧页应用内小窗")
            bridge.stop()
        }
        if let softwareBridge,
           softwareBridge !== excludingSoftware,
           softwareBridge.isActiveOrStarting {
            DiaryStore.shared.add(
                "回到播放界面：收起旧页应用内小窗（软件内核）")
            softwareBridge.stop()
        }
    }

    /// 首页开始播放时自动退小窗并保存进度（用户定）：
    /// 小窗还浮在首页上、首页条目又开始出声就是双窗
    /// 双声。首页正式激活出声前调用——先把小窗当前
    /// 进度经引擎 onProgress 落历史（会话回调还在，
    /// 与播放页 saveProgressNow 同口径），再暂停停窗；
    /// 托管引用留给 onStopped/watchAdoptedStart 按原
    /// 路释放（软件桥延迟拆除也在那条路上），这里不
    /// 抢拆。点窗回 App 交接态（窗已关、引擎还被托
    /// 管续播）同样保存后停播释放。excluding 为首页
    /// 本条引擎，万一同引擎不误退自己
    func retireAdoptedPiPForHomePlayback(
        excluding homeEngine: PlaybackEngine
    ) {
        guard !homeRetireInFlight else { return }
        if let engine, engine !== homeEngine {
            homeRetireInFlight = true
            handoverWatch?.cancel()
            saveAdoptedProgress(engine, software: false)
            engine.pause()
            engine.pictureInPictureActive = false
            activityManager?.endFromNonisolatedContext()
            activityManager = nil
            if let bridge, bridge.isActiveOrStarting {
                bridge.autoStartEnabled = false
                bridge.stop()
            } else {
                bridge?.autoStartEnabled = false
                self.engine = nil
                self.bridge = nil
                homeRetireInFlight = false
            }
        }
        if let softwareEngine, softwareEngine !== homeEngine {
            homeRetireInFlight = true
            handoverWatch?.cancel()
            saveAdoptedProgress(softwareEngine, software: true)
            softwareEngine.pause()
            softwareEngine.pictureInPictureActive = false
            activityManager?.endFromNonisolatedContext()
            activityManager = nil
            if let softwareBridge,
               softwareBridge.isActiveOrStarting {
                softwareBridge.autoStartEnabled = false
                softwareBridge.stop()
            } else {
                softwareBridge?.autoStartEnabled = false
                softwareBridge?.runDeferredTeardown()
                self.softwareEngine = nil
                self.softwareBridge = nil
                homeRetireInFlight = false
            }
        }
    }

    /// 退小窗前保存进度：位置/时长任一有效就经引擎
    /// onProgress 落历史，续看从这里接
    private func saveAdoptedProgress(
        _ engine: PlaybackEngine, software: Bool
    ) {
        guard engine.duration > 0 || engine.currentTime > 0
        else { return }
        engine.onProgress?(engine.currentTime, engine.duration)
        DiaryStore.shared.add(
            "首页播放：自动退小窗并保存进度《"
                + "\(engine.currentRequest?.title ?? "未知内容")》"
                + " \(safeSecondsInt(engine.currentTime))/\(safeSecondsInt(engine.duration)) 秒"
                + (software ? "（软件内核）" : "")
        )
    }

    /// 离场启动小窗失败兜底：启动在途时页面已走，
    /// 失败不会有 didStop——3 秒后仍未成窗就暂停释
    /// 放，防无界面引擎在应用内继续出声
    private func watchAdoptedStart(
        engine: PlaybackEngine?, software: Bool, elapsed: Int = 0
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            [weak self, weak engine] in
            guard let self, let engine else { return }
            // 换直连/重建待启动最长 6 秒：在途未定局时
            // 每 3 秒复查、最多约 12 秒，定局未成窗才收
            let starting = software
                ? (self.softwareEngine === engine
                    && self.softwareBridge?.isActiveOrStarting == true
                    && self.softwareBridge?.isActive != true)
                : (self.engine === engine
                    && self.bridge?.isActiveOrStarting == true
                    && self.bridge?.isActive != true)
            if starting, elapsed + 3 < 12 {
                self.watchAdoptedStart(
                    engine: engine, software: software,
                    elapsed: elapsed + 3)
                return
            }
            if software {
                guard self.softwareEngine === engine,
                      let bridge = self.softwareBridge,
                      !bridge.isActiveOrStarting else { return }
                DiaryStore.shared.add(
                    "应用内小窗启动未成窗，暂停释放托管（软件内核）")
                bridge.autoStartEnabled = false
                engine.pause()
                engine.pictureInPictureActive = false
                bridge.runDeferredTeardown()
                self.activityManager?.end()
                self.activityManager = nil
                self.softwareEngine = nil
                self.softwareBridge = nil
            } else {
                guard self.engine === engine,
                      let bridge = self.bridge,
                      !bridge.isActiveOrStarting else { return }
                DiaryStore.shared.add(
                    "应用内小窗启动未成窗，暂停释放托管")
                bridge.autoStartEnabled = false
                engine.pause()
                engine.pictureInPictureActive = false
                self.activityManager?.end()
                self.activityManager = nil
                self.engine = nil
                self.bridge = nil
            }
        }
    }

    /// 托管小窗续播看守：小窗挂着返回收藏等页面时，
    /// 源视图离窗会让系统/内核把播放暂停（小窗还在、
    /// 画面冻住），而页面已走、delegate 回写又被延迟
    /// 拆除断开，无人续播。托管后 12 秒内每 0.8 秒查
    /// 一次真实播放态：意图在播却真暂停就补 play。
    /// 只守返回转场这一段，不长期顶用户在小窗里的
    /// 主动暂停（软件桥另有 pipUserPaused 直接放行）
    private func watchAdoptedResume(
        engine: PlaybackEngine, software: Bool,
        elapsed: Double = 0
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            [weak self, weak engine] in
            guard let self, let engine else { return }
            let stillAdopted = software
                ? self.softwareEngine === engine
                : self.engine === engine
            let bridgeActive = software
                ? (self.softwareBridge?.isActiveOrStarting == true
                    && self.softwareBridge?.pipUserPaused != true)
                : self.bridge?.isActiveOrStarting == true
            guard stillAdopted, bridgeActive else { return }
            if !engine.isPaused, engine.phase == .ready {
                let actuallyPaused = software
                    ? engine.softwareControl?.kernelIsPlaying() == false
                    : engine.player.timeControlStatus == .paused
                if actuallyPaused {
                    DiaryStore.shared.add(
                        "托管小窗返回页面后被暂停，按播放意图续播"
                            + (software ? "（软件内核）" : ""))
                    engine.play()
                }
            }
            if elapsed + 0.8 < 12 {
                self.watchAdoptedResume(
                    engine: engine, software: software,
                    elapsed: elapsed + 0.8)
            }
        }
    }

    func adopt(
        _ engine: PlaybackEngine, bridge: PiPBridge,
        activityManager: PlaybackActivityManager? = nil
    ) {
        self.activityManager = activityManager
        engine.pictureInPictureActive = true
        handoverWatch?.cancel()
        homeRetireInFlight = false
        // adopt 前收旧托管：旧桥/旧引擎不许与新托管并存
        if let oldBridge = self.bridge, oldBridge !== bridge {
            oldBridge.onStopped = nil
            oldBridge.autoStartEnabled = false
            if oldBridge.isActiveOrStarting { oldBridge.stop() }
            if let oldEngine = self.engine, oldEngine !== engine {
                oldEngine.pause()
            }
        }
        self.engine = engine
        self.bridge = bridge
        watchAdoptedStart(engine: engine, software: false)
        watchAdoptedResume(engine: engine, software: false)
        bridge.onStopped = { [weak self, weak engine, weak bridge] in
            // 身份验真：旧托管的迟到 onStopped 不许清新托管
            guard let self, self.engine === engine,
                  self.bridge === bridge else { return }
            self.homeRetireInFlight = false
            // 点窗回 App（2.3.0，症状 2）：restore 代理已
            // 记下标记——用户要点回 App 里继续看，不静默
            // 暂停。保持播放意图交前台接管（推荐流/播放
            // 页出声仲裁会暂停本引擎），看守随后释放；
            // 点 X 关闭走下面原路暂停释放
            if bridge?.restoreRequested == true {
                bridge?.restoreRequested = false
                DiaryStore.shared.add(
                    "小窗回 App：系统小窗已关闭，保持播放意图交前台接管（未暂停）"
                )
                self.watchRestoreHandover(
                    engine: engine, bridge: bridge,
                    software: false, elapsed: 0
                )
                return
            }
            engine?.pause()
            engine?.pictureInPictureActive = false
            bridge?.autoStartEnabled = false
            // 关窗终局收岛（181）
            self.activityManager?.endFromNonisolatedContext()
            self.activityManager = nil
            self.engine = nil
            self.bridge = nil
        }
    }

    /// 软件内核小窗进行中退出播放页（修复轮 11）：引擎
    /// 与小窗桥一起托管续命（coordinator 的 teardown
    /// 已在小窗激活时自动延迟）；小窗关闭后暂停引擎
    /// 并执行延迟拆除，再释放托管。
    func adoptSoftware(
        _ engine: PlaybackEngine, bridge: SoftwarePiPBridge,
        activityManager: PlaybackActivityManager? = nil
    ) {
        self.activityManager = activityManager
        engine.pictureInPictureActive = true
        handoverWatch?.cancel()
        homeRetireInFlight = false
        if let oldBridge = softwareBridge, oldBridge !== bridge {
            oldBridge.onStopped = nil
            oldBridge.autoStartEnabled = false
            if oldBridge.isActiveOrStarting { oldBridge.stop() }
            oldBridge.runDeferredTeardown()
            if let oldEngine = softwareEngine, oldEngine !== engine {
                oldEngine.pause()
            }
        }
        softwareEngine = engine
        softwareBridge = bridge
        watchAdoptedStart(engine: engine, software: true)
        watchAdoptedResume(engine: engine, software: true)
        bridge.onStopped = { [weak self, weak engine, weak bridge] in
            guard let self, self.softwareEngine === engine,
                  self.softwareBridge === bridge else { return }
            self.homeRetireInFlight = false
            // 点窗回 App（2.3.0，症状 2）：与系统桥同口
            // 径——保持播放意图交前台接管，延迟拆除随看
            // 守释放时再执行（不立即拆：拆了层就没声了）
            if bridge?.restoreRequested == true {
                bridge?.restoreRequested = false
                DiaryStore.shared.add(
                    "小窗回 App：软件小窗已关闭，保持播放意图交前台接管（未暂停）"
                )
                self.watchRestoreHandover(
                    engine: engine, bridge: bridge,
                    software: true, elapsed: 0
                )
                return
            }
            engine?.pause()
            engine?.pictureInPictureActive = false
            bridge?.autoStartEnabled = false
            bridge?.runDeferredTeardown()
            // 关窗终局收岛（181）
            self.activityManager?.endFromNonisolatedContext()
            self.activityManager = nil
            self.softwareEngine = nil
            self.softwareBridge = nil
        }
    }

    /// 小窗回 App 交接看守（2.3.0，症状 2）：点窗回 App
    /// 时托管引擎保持播放、交前台接管——看守 5 秒一拍：
    /// 接管方（推荐流/播放页）出声仲裁暂停本引擎即释
    /// 放；60 秒无人接管则安全停播释放，防无界面会话
    /// 无限续播。点 X 关闭不走这里（onStopped 直接
    /// 暂停释放）
    private var handoverWatch: DispatchWorkItem?
    private func watchRestoreHandover(
        engine: PlaybackEngine?, bridge: AnyObject?,
        software: Bool, elapsed: Int
    ) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let stillHeld = software
                ? self.softwareEngine === engine
                : self.engine === engine
            guard stillHeld, let engine else { return }
            if !engine.isPlaying || elapsed + 5 >= 60 {
                let timedOutStillPlaying = engine.isPlaying
                if engine.isPlaying {
                    DiaryStore.shared.add(
                        "小窗回 App 交接：60 秒无人接管，安全停播释放")
                    engine.pause()
                } else {
                    DiaryStore.shared.add(
                        "小窗回 App 交接：已被前台接管，释放托管")
                }
                engine.pictureInPictureActive = false
                if software {
                    (bridge as? SoftwarePiPBridge)?
                        .runDeferredTeardown()
                    self.softwareEngine = nil
                    self.softwareBridge = nil
                } else {
                    self.bridge?.autoStartEnabled = false
                    self.engine = nil
                    self.bridge = nil
                }
                // 交接释放收岛（181）：无人接管停播后
                // 岛/锁屏/远程命令不残留；已被接管时
                // 新页已 begin 自己的活动，end 同一
                // 管理器会误收——只在停播分支收
                if timedOutStillPlaying {
                    self.activityManager?.endFromNonisolatedContext()
                }
                self.activityManager = nil
                return
            }
            self.watchRestoreHandover(
                engine: engine, bridge: bridge,
                software: software, elapsed: elapsed + 5
            )
        }
        handoverWatch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }
}

// MARK: - 播放层（AVPlayerLayer + 画面比例布局）

/// 承载 AVPlayerLayer 的视图：画面比例按 Flutter VideoFit 的
/// 尺寸规则算 layer 帧（auto/crop 用 min/max fit、fitWidth/
/// fitHeight 单边定尺、original 按像素/像素比、4:3/16:9 先
/// 换目标比例再 fit），gravity 恒为 resize（帧已是目标比例）。
final class PlayerContainerView: UIView {
    let playerLayer = AVPlayerLayer()
    /// 小窗桥引用（makeUIView 时注入）：供 dismantleUIView
    /// 在视图拆除时编排桥的销毁顺序（修复轮 15）
    weak var pipBridge: PiPBridge?
    // 同值不布局：updateUIView 随整页重算高频调用，
    // 无条件 didSet 会让播放中每拍强制 layout 一遍
    var fit: VideoFitMode = .auto {
        didSet { if oldValue != fit { setNeedsLayout() } }
    }
    var videoSize: CGSize = .zero {
        didSet { if oldValue != videoSize { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resize
        layer.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = Self.frame(
            fit: fit, videoSize: videoSize, box: bounds
        )
    }

    static func frame(fit: VideoFitMode, videoSize: CGSize, box: CGRect) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0, box.width > 0, box.height > 0 else {
            return box
        }
        let aspect = Double(videoSize.width / videoSize.height)
        func fitted(_ targetAspect: Double, fill: Bool) -> CGSize {
            let height = fill
                ? max(box.height, box.width / targetAspect)
                : min(box.height, box.width / targetAspect)
            return CGSize(width: height * targetAspect, height: height)
        }
        let size: CGSize
        switch fit {
        case .auto:
            size = fitted(aspect, fill: false)
        case .crop:
            size = fitted(aspect, fill: true)
        case .stretch:
            size = box.size
        case .fitWidth:
            size = CGSize(width: box.width, height: box.width / aspect)
        case .fitHeight:
            size = CGSize(width: box.height * aspect, height: box.height)
        case .original:
            let scale = Double(UIScreen.main.scale)
            size = CGSize(width: Double(videoSize.width) / scale,
                          height: Double(videoSize.height) / scale)
        case .ratio4x3:
            size = fitted(aspect < 1 ? 3.0 / 4.0 : 4.0 / 3.0, fill: false)
        case .ratio16x9:
            size = fitted(aspect < 1 ? 9.0 / 16.0 : 16.0 / 9.0, fill: false)
        }
        return CGRect(
            x: box.midX - size.width / 2,
            y: box.midY - size.height / 2,
            width: size.width, height: size.height
        )
    }
}

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let fit: VideoFitMode
    let videoSize: CGSize
    /// 小窗桥（小窗规则）：只有播放界面传桥；推荐流
    /// 等非播放界面传 nil——不建 PiP 控制器，退后台
    /// 绝不自动进小窗
    let pipBridge: PiPBridge?

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.playerLayer.player = player
        view.fit = fit
        view.videoSize = videoSize
        view.backgroundColor = .black
        view.pipBridge = pipBridge
        // 补启校验的宿主取样（2.2.16）：桥靠它判页
        // 内表面是否已入窗呈上
        pipBridge?.hostView = view
        pipBridge?.attach(to: view.playerLayer)
        return view
    }

    func updateUIView(_ view: PlayerContainerView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
            pipBridge?.attach(to: view.playerLayer)
        }
        view.pipBridge = pipBridge
        pipBridge?.hostView = view
        view.fit = fit
        view.videoSize = videoSize
        view.backgroundColor = .black
    }

    /// 拆除编排（修复轮 15，返回闪退候选 3）：旧版没有
    /// dismantleUIView，退出时不摘 player、不停用小窗
    /// 控制器，引擎/桥/图层三者同批销毁无任何顺序。
    /// 现先拆桥（小窗进行中由桥内部守门跳过、走托管
    /// 路径），再摘图层上的 player
    static func dismantleUIView(
        _ view: PlayerContainerView, coordinator: ()
    ) {
        let pipActive = view.pipBridge?.isActiveOrStarting == true
        view.pipBridge?.teardown()
        if !pipActive {
            view.playerLayer.player = nil
        }
        view.pipBridge = nil
    }
}

/// 隐藏的系统音量视图：滑动调音量时靠它的 UISlider 改系统音量
struct SystemVolumeView: UIViewRepresentable {
    static weak var shared: MPVolumeView?

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 1, height: 1))
        view.alpha = 0.02
        Self.shared = view
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {}

    static func setVolume(_ value: Float) {
        guard let view = shared else { return }
        for subview in view.subviews {
            if let slider = subview as? UISlider {
                slider.value = value
                return
            }
        }
    }

    static var currentVolume: Float {
        AVAudioSession.sharedInstance().outputVolume
    }
}

// MARK: - 播放会话

/// 播放会话：由调用方（详情页 / 文件浏览页 / 历史页 / 下载页）
/// 持有，把「当前播的是哪一集/哪个文件」的知识留在调用方，
/// 播放页只在进度、播完、上下集、选集、恢复时喊它。
final class PlaybackSession {
    var index: Int = 0
    var canNext: Bool = false
    var canPrevious: Bool = false
    /// 顶部栏标题（剧名/文件名，不带集号）
    var displayTitle: String = ""
    /// 剧目封面（修复轮 18）：竖屏播横屏视频时上下
    /// 空白区的模糊背景填充用；无封面的会话（文件/
    /// 下载）为空，播放页回落纯黑底
    var coverURL: String = ""
    /// 选集面板的条目标签（与 index 同序）
    var episodeLabels: [String] = []
    var onProgress: ((PlaybackSession, Double, Double) -> Void)?
    /// 立即落历史+推（159）：播放开始/暂停/退出/
    /// 切集走这里，未注入时回落 onProgress
    var onImmediateProgress:
        ((PlaybackSession, Double, Double) -> Void)?
    var onNext: ((PlaybackSession) async -> PlaybackRequest?)?
    var onPrevious: ((PlaybackSession) async -> PlaybackRequest?)?
    var onSelectEpisode: ((PlaybackSession, Int) async -> PlaybackRequest?)?
    /// 恢复时重新取址（重走 resolveMedia / 重新 target）
    var onRefresh: ((PlaybackSession) async -> PlaybackRequest?)?
    /// 恢复链失败反馈（build252）：播放页/推荐流
    /// 在调 onRefresh 前把当前失败变体的线路
    /// id/名写这里，onRefresh 的取址闭包消费一次
    /// （consumeRecoveryFeedback）并经
    /// task.forceRefresh/playbackFailed/
    /// failedSiteId/failedLineName 传给模块；
    /// 闭包本轮不取址（如截流会话前两次留给
    /// 回网页）时保留，下一轮刷新再消费，不串
    /// 到切集/预解析（那两路不消费）
    var pendingFailedSiteId: String = ""
    var pendingFailedLineName: String = ""
    var pendingForceRefresh: Bool = false
    /// 待报失败线路队列（build255 网飞猫）：
    /// 卡顿切线连败多条时逐条排队，每次重取址
    /// 经 task.failedSiteId 报一条给源记健康账
    /// ——旧版只留最后一条，先失败的坏线源永
    /// 远学不到、健康排行降不了它的权
    var pendingFailedQueue:
        [(siteId: String, lineName: String)] = []
    /// 本会话已失败线路 id 集（build255）：恢复
    /// 链本地换变体时排除，不反复选坏线；全线
    /// 都失败过则本地无可选、走重取址由源按
    /// 健康降权后顺序给线（保可播）
    var failedSiteIdsThisSession: Set<String> = []

    /// 记一次恢复失败反馈（当前请求认领的线路）
    func noteRecoveryFailure(_ request: PlaybackRequest) {
        let variant = request.currentVariant
        let siteId = variant?.siteId ?? request.siteId
        let lineName = variant?.lineName
            ?? request.lineName
        pendingFailedSiteId = siteId
        pendingFailedLineName = lineName
        pendingForceRefresh = true
        if !siteId.isEmpty {
            failedSiteIdsThisSession.insert(siteId)
            if !pendingFailedQueue.contains(
                where: { $0.siteId == siteId }) {
                pendingFailedQueue.append(
                    (siteId: siteId, lineName: lineName))
            }
        }
    }

    /// 消费恢复失败反馈（队列逐条取，一次一用；
    /// 队列还有剩余时 forceRefresh 保持真，
    /// 下一轮重取址继续报下一条坏线）
    func consumeRecoveryFeedback()
        -> (forceRefresh: Bool, failedSiteId: String,
            failedLineName: String) {
        if !pendingFailedQueue.isEmpty {
            let head = pendingFailedQueue.removeFirst()
            pendingFailedSiteId =
                pendingFailedQueue.first?.siteId ?? ""
            pendingFailedLineName =
                pendingFailedQueue.first?.lineName ?? ""
            pendingForceRefresh =
                !pendingFailedQueue.isEmpty
            return (true, head.siteId, head.lineName)
        }
        defer {
            pendingForceRefresh = false
            pendingFailedSiteId = ""
            pendingFailedLineName = ""
        }
        return (pendingForceRefresh, pendingFailedSiteId,
                pendingFailedLineName)
    }
    /// 相邻集预解析缓存（修复轮 25）：预解析好的请求
    /// 按集号存这里，上下集/选集 handler 先查缓存、
    /// 命中就不必在切集当口再走一遍模块取址（切集
    /// 卡的主因）；新鲜度 5 分钟（签名地址会老化，
    /// 与馈流预解析同口径）；恢复路径 onRefresh 不
    /// 查缓存、永远重新取址，缓存里的地址播不动时
    /// 恢复链会自己换新
    var episodeCache: [Int: (request: PlaybackRequest, at: Date)] = [:]
    /// 预解析指定集（不推进 index、不动 canNext /
    /// canPrevious）：工厂注入，播放页在当前集就绪
    /// 后对相邻集调用，结果存 episodeCache；本地
    /// 文件等无模块取址的会话不注入（nil = 不预取）
    var onPrefetchEpisode: ((PlaybackSession, Int) async -> Void)?
    /// 本地播放失败时的「改为在线播放」
    var onlineFallback: ((PlaybackSession) async -> PlaybackRequest?)?
    /// 原生失败回网页兜底（181，截流切原生专用）：
    /// 截流会话 onRefresh=nil、恢复链无址可取，
    /// 终局失败页据此出「回网页播放」钮；调用方
    /// 负责撤播放页后重新呈现官方网页（同集）。
    /// 注入方须保留 episodeLabels/canNext/
    /// canPrevious，不得再清空（见下）
    var onWebFallback: ((PlaybackSession) -> Void)?
    /// 切集/选集/自动连播回网页（181）：截流会话
    /// 无原生取址 handler 时，上下集/选集/连播
    /// 不再是死钮——播放页把目标集号交给调用方
    /// 并撤页，调用方以该集重新打开官方网页截流。
    /// 前提：调用方保留 episodeLabels 与
    /// canNext/canPrevious 真值
    var onEpisodeWebFallback: ((PlaybackSession, Int) -> Void)?

    /// 查预解析缓存：命中且在新鲜期内才返回
    func cachedEpisode(_ index: Int) -> PlaybackRequest? {
        guard let hit = episodeCache[index] else { return nil }
        guard Date().timeIntervalSince(hit.at) < 300 else { return nil }
        return hit.request
    }
    /// handler 取址失败时的原始错误（播放页以 toast 透出）
    var lastError: String?
    /// handler 取址撞锁集时的结构化信息（与 lastError 同步
    /// 写入/清除，失败页据此呈现锁集提示）
    var lastLockedEpisode: LockedEpisodeInfo?
    /// 弹幕数据源：站源详情页注入（模块声明弹幕能力才有），
    /// 按集生成弹幕任务（与取流任务同源）；无则不渲染弹幕
    /// 当前源显示名（build269）：清晰度面板给本源
    /// 画质标源名，与共用源画质并列区分来源
    var sourceName: String = ""
    /// 共用源同集画质（build269 试点）：调用方注入，
    /// 只查「共用历史与收藏」勾选集里的其他源，
    /// 未勾选源绝不查不显；共用源没有这部剧/没
    /// 有这一集/取不到可播流时该源整组不返回、
    /// 面板不显示。nil = 本会话不做共用画质
    var sharedQualityVariants:
        (@MainActor (PlaybackSession) async
            -> [PlaybackVariant])?
    var danmakuProvider: ModuleProvider?
    var danmakuTaskForEpisode: ((Int) -> [String: Any]?)?

    /// 指定集的弹幕任务（无数据源返回 nil）
    func danmakuTask(for index: Int) -> [String: Any]? {
        danmakuTaskForEpisode?(index)
    }
}

// MARK: - 播放页

/// 播放页：单一控件层（AVPlayerLayer + 自绘控件），布局与行为
/// 以 Flutter 版 PlayerSurface 为唯一规格：顶部栏（返回/标题/
/// 画中画/设置）、手势区（点按显隐、双击快进快退、长按倍速、
/// 横滑进度、竖滑亮度/音量或切集）、底部渐变上的进度条与
/// 工具栏（上下集/播放/时间/清晰度/倍速/画面比例/选集/
/// 定时/画中画）、锁定、暂停标记、加载与失败状态。
/// 控件外观用系统玻璃与系统菜单/sheet（用户 2026-11-27 定：
/// 功能与行为对齐优先，外观用系统控件即可）。
struct PlayerPage: View {
    let request: PlaybackRequest
    var session: PlaybackSession? = nil
    /// 延迟首播取址（修复轮 26）：有值时先进页再取址
    /// （request 只作占位、不装载），取到才装载引擎；
    /// 入口页不再等取址完才推页——治「点继续播放先
    /// 卡几秒才进界面」（详情页/历史/馈流全屏共用）
    var initialResolve: (() async -> PlaybackRequest?)? = nil

    init(
        request: PlaybackRequest,
        session: PlaybackSession? = nil,
        initialResolve: (() async -> PlaybackRequest?)? = nil
    ) {
        self.request = request
        self.session = session
        self.initialResolve = initialResolve
        // 创建留痕不在 init（2.2.12）：SwiftUI 父视
        // 图每 5 秒重算 body（进度回写历史）都会重建
        // 本结构体、重跑 init——#33 里 126 行全是重跑
        // 的旧请求标题，页面本身并未重建（引擎
        // @StateObject 存活、播放不间断）。留痕改到
        // onAppear + 一次性标志，只在真正挂载时记一次
    }

    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var danmakuPreferences: DanmakuPreferencesStore
    @StateObject private var engine = PlaybackEngine()
    @StateObject private var danmakuController = DanmakuController()
    /// build263 弹幕延迟加载任务（首帧/缓冲≥3 秒
    /// 或起播后 2 秒才真加载，切集取消旧任务）
    @State private var danmakuDelayTask: Task<Void, Never>?
    @StateObject private var pipBridge = PiPBridge()
    @StateObject private var softwarePipBridge = SoftwarePiPBridge()
    /// 播放界面在场（小窗规则）：自动小窗只限播放
    /// 界面在场时——离场（退回详情/推荐流）即关两个
    /// 桥的自动标志，非播放界面退后台不弹小窗
    @State private var isOnScreen = false
    /// 本页是否已计入在屏计数（防 onAppear 重复触发
    /// 计数泄漏，之后应用内小窗永远启动不了）
    @State private var countedOnScreen = false
    /// 灵动岛 / 锁屏正在播放（修复轮 29）
    @StateObject private var activityManager =
        PlaybackActivityManager()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var currentRequest: PlaybackRequest?
    /// 延迟首播取址进行中（修复轮 26）：加载态由它与
    /// 引擎 .loading 并列驱动
    @State private var initialResolving = false
    /// 进播放封面衔接（同步安卓 390）：首帧前用
    /// 详情页已缓存的封面压暗垫底，替代黑屏+转圈
    /// 硬切；首帧证据到（或失败落页）即淡出撤下，
    /// 之后恢复/切集不再回来（切集有末帧卡接管）
    @State private var entryCoverActive = true
    /// 入口封面首帧等待代次：迟到轮询凭它作废
    @State private var entryCoverWaitGeneration = 0
    /// 首启已完成（优化轮 ㉕㉑）：同一页第二次 start
    /// 只同步设置，不重走取址/加载全链
    @State private var didStart = false
    /// 流量播放提醒（改动14）：蜂窝门确认态。进页
    /// 首次 start 前若开关开 + 蜂窝网络 + 非本地
    /// 文件，先弹确认、暂不取址装载；确认后置位
    /// 并重走 start，取消返回。切集/连播不重问
    @AppStorage("lvguo.cellularPlayReminder")
    private var cellularPlayReminder = true
    @State private var cellularConfirmed = false
    @State private var cellularGateChecking = false
    @State private var showCellularConfirm = false
    /// 倍速记忆（改动15）：本页临时倍速。播放器里
    /// 改速先记这里（显示与引擎同源）；记忆开时
    /// 另落盘 rememberedSpeed，关时只管本页
    @State private var sessionSpeed: Double?
    /// 手动切过画质（改动15）：默认画质只管起播/
    /// 切集，手动选档后重试/重装不许被默认画质
    /// 覆盖回去；切集时复位
    @State private var qualityManuallyChosen = false

    /// 当前生效倍速：本页临时 > 记忆的上次倍速
    /// （记忆开）> 默认倍速
    private var currentSpeed: Double {
        if let sessionSpeed { return sessionSpeed }
        if settings.speedMemoryEnabled,
           settings.rememberedSpeed > 0 {
            return settings.rememberedSpeed
        }
        return settings.speed
    }

    /// 播放器里改速（倍速记忆改动15）：引擎即时
    /// 生效 + 本页显示跟随；记忆开才落盘，默认
    /// 倍速 settings.speed 不被播放器改速污染
    private func applySpeedChoice(_ speed: Double) {
        sessionSpeed = speed
        engine.playbackRate = Float(speed)
        if settings.speedMemoryEnabled {
            settings.rememberedSpeed = speed
        }
        if !engine.isPaused { engine.play() }
    }
    /// 创建留痕已记（2.2.12）：见 init 处注释
    @State private var didLogPageCreated = false
    @State private var initialResolveTask: Task<Void, Never>?
    /// 加载看门狗（修复轮 29）：加载态（页内取址 /
    /// 引擎 .loading）持续 30 秒不落定就强制落失败
    /// 页，不许无限转圈（真机卡「正在检查可用变体」）
    @State private var loadingWatchdog: Task<Void, Never>?
    /// 回前台补续播的延迟复查（2.2.2 线 A）：回前台
    /// 时小窗还没落定、恢复检查被小窗门跳过后，0.8
    /// 秒后补查一次，防跳过一次就永远没人续播
    @State private var deferredResumeCheck: Task<Void, Never>?
    @State private var foregroundAnchorPosition: Double?
    /// 回前台失败重装节流（2.3.0，症状 1）：.failed
    /// 重装两次之间至少隔 5 秒，防重装又快败、延迟复
    /// 查几拍内连着重装烧预算
    @State private var lastFailedReloadAt: Date?
    @State private var switching = false
    /// 在途相邻集预取（218 切集闪退竞态）：新一轮预取/
    /// 切集/选集先取消上一轮，旧任务迟到不许再给已切
    /// 走的目标预开影子解码器
    @State private var prefetchTask: Task<Void, Never>?
    /// 切集装载在途（2.2.1 线 B）：applySwitched 发
    /// 起 isSwitch 装载时置真、引擎落定（ready /
    /// failed / idle）即清——在途期间中央加载浮层
    /// 不许出（无封面卡的自动连播切集也会闪「正在
    /// 准备播放」一类字眼，用户点名不要）
    @State private var switchLoadActive = false
    /// 自动连播在途（播完/片尾触发到新集装载发出）：
    /// 这段窗口引擎仍是上一集 ready+paused，暂停大钮
    /// 会闪现在末帧上；且自动切集不许把已隐藏的控件
    /// 强制弹出（applySwitched 按 auto 分流）
    @State private var autoAdvancing = false
    @State private var controlsVisible = true
    @State private var locked = false
    @State private var lockPeek = false
    @State private var hint: String?
    @State private var toast: String?
    @State private var showSettings = false
    @State private var showEpisodes = false
    /// 页内二级面板（倍速/清晰度/比例/定时）：不用系统
    /// Menu——系统菜单锚在底栏、向上展开后上半截落在
    /// 手势层判定区外，点按被全屏手势层同时收到并
    /// toggle 隐藏控件，菜单宿主被拆、选项点不到。
    /// 页内面板置于 ZStack 最上层、自带遮罩拦截，
    /// 每行 52pt 全宽命中，点选立即生效并关闭
    @State private var secondaryPanel: SecondaryPanel?
    /// 手动切画质待确认 toast（181）：旧版 load
    /// 一发就 toast「已切换」，新档播不动/被门控
    /// 改选时标签与实际不一致。等引擎 ready 且
    /// 当前请求确为所选变体才报成功
    /// 共用源画质（build269）：打开清晰度面板时
    /// 串行查勾选共用源同集画质并缓存到本集；
    /// 切集后集号对不上自动作废重查。查不到的
    /// 源不进列表（没有这个视频就不显示）
    @State private var sharedVariants: [PlaybackVariant] = []
    @State private var sharedVariantsEpisode: Int = -1
    @State private var sharedVariantsLoading = false
    @State private var sharedVariantsTask: Task<Void, Never>?
    @State private var pendingQualityToast:
        (title: String, quality: Int, url: URL?,
         playlistText: String?)?

    private enum SecondaryPanel: Equatable {
        case speed
        case quality
        case fit
        case sleep
    }

    // 手势状态
    @State private var dragSeekTarget: Double?
    @State private var streakSeconds: Double = 0
    @State private var streakDirection: Double = 0
    @State private var levelBadge: (icon: String, fraction: Double)?
    @State private var episodeHint: String?
    @State private var boostActive = false
    /// 长按序贯手势的落点已判定标记（修复轮 26）：一
    /// 次按下只判一次区，抬手复位
    @State private var boostPressTracked = false
    /// 长按倍速结束时刻：抬手后同一次按下的单击/双击
    /// 回调若迟到，凭它吞掉，不误 toggle 控件/播停
    @State private var boostEndedAt: Date?
    @State private var scrubValue: Double?
    /// 234 进度条拖动态：滑块放大 + 时间气泡只在拖动时出
    @State private var isScrubbingProgress = false
    /// 进度条轨道实测宽（轨道点按按比例 seek 用）
    @State private var sliderTrackWidth: CGFloat = 0
    /// 进度条松手后的钉住释放计时（优化轮 ㉔）：seek
    /// 落位前 scrubValue 不清、滑块不回跳；引擎位置
    /// 追上时经 onChange 提前释放，本计时只作兜底
    @State private var scrubReleaseWork: DispatchWorkItem?

    // 播放设置面板状态（会话级，对齐 Flutter 播放设置 sheet）
    @State private var fitOverride: VideoFitMode?
    @State private var eqBrightness = 0
    @State private var eqContrast = 0
    @State private var eqSaturation = 0
    @State private var sleepOption: SleepOption = .off
    @State private var sleepDeadline: Date?
    /// 定时关闭默认时长已应用标记（改动13）：
    /// 只在播放页首次出现时应用一次，回页不
    /// 覆盖用户本次播放里临时改的定时
    @State private var sleepDefaultApplied = false

    private enum SleepOption: Equatable {
        case off
        case episodeEnd
        case minutes(Int)
    }

    private enum DragKind: Equatable {
        case none
        case seek
        case level(brightness: Bool, start: Double)
        case episode
    }
    @State private var dragKind: DragKind = .none
    @State private var dragStartPosition: Double = 0

    // 切集滑动效状态（修复轮 25，抖音式）：竖屏上下
    // 滑切集时画面跟手、目标集封面卡从屏幕边缘跟入，
    // 松手整页滑过交接；封面卡定格后停留到新集首帧
    // 出现再淡出——治「横版视频竖屏播时切集看不出
    // 来」（旧版只有一行小字提示 + 硬切黑屏加载）
    @State private var episodeSlideOffset: CGFloat = 0
    @State private var episodeCard: EpisodeSwitchCard?
    @State private var episodeCardSettled = false
    @State private var episodeCardOpacity: Double = 1
    /// 切集卡代次：迟到的动画收尾任务凭它作废
    @State private var episodeCardGeneration = 0
    /// 上一集末帧快照（优化轮 ⑰）：切集瞬间抓当前
    /// 帧作卡面打底——新集帧未上屏前用户看到的是上
    /// 一集真实画面（定格）而非封面 + 转圈或黑屏；
    /// 抓不到（系统内核/无帧）时为空、卡面回落剧目
    /// 封面（既有行为）
    @State private var episodeCardSnapshot: UIImage?
    /// 首帧等待代次（优化轮 ⑰）：迟到的轮询凭它作废
    @State private var cardFrameWaitGeneration = 0

    private struct EpisodeSwitchCard {
        let targetIndex: Int
        let label: String
        let isNext: Bool
        /// 卡在滑动轴上的基准位移：从下方跟入为
        /// +屏高、从上方跟入为 -屏高；定格后归 0
        /// （与画面偏移的快照互换在卡的遮盖下完成，
        /// 见 settleEpisodeCard）
        var baseOffset: CGFloat
    }

    /// 切集滑动的整屏跨度（窗口高，取不到回落主屏高）
    private var slideSpan: CGFloat {
        if windowSize.height > 0 { return windowSize.height }
        return UIScreen.main.bounds.height
    }

    /// 小窗三值取证（2.3.0，未证实清单 1）：两桥旗 +
    /// 控制器真值同行——恢复守门落空时一眼看出是桥旗
    /// 卡死（旗真而控制器假）还是小窗真在跑
    private var pipGateTrace: String {
        "软件桥 isActive=\(softwarePipBridge.isActive)"
            + "（控制器 \(softwarePipBridge.controllerIsActive)）"
            + " · 系统桥 isActive=\(pipBridge.isActive)"
            + "（控制器 \(pipBridge.controller?.isPictureInPictureActive ?? false)）"
    }

    private var activeRequest: PlaybackRequest { currentRequest ?? request }
    private var fit: VideoFitMode {
        fitOverride ?? VideoFitMode(rawValue: settings.videoFit) ?? .auto
    }
    private var displayTitle: String {
        if let session, !session.displayTitle.isEmpty { return session.displayTitle }
        return activeRequest.title
    }
    private var displayPosition: Double {
        scrubValue ?? dragSeekTarget ?? engine.currentTime
    }

    /// 当前画面实际渲染矩形（修复轮 11，弹幕锚定用）：
    /// 系统内核与 PlayerLayerView 内部完全同式；软件
    /// 内核（2.3.5，Q4）：容器按同一公式算帧，渲染视
    /// 图框内拉伸填满，矩形即容器帧（crop 时矩形可超
    /// 出屏幕，position 居中裁切与渲染一致）。任一尺
    /// 寸未知时回退整屏
    private func videoRect(in size: CGSize) -> CGRect {
        let box = CGRect(origin: .zero, size: size)
        if engine.activeKernel == .software {
            // 软件内核（2.3.5，Q4）：画面帧即容器按
            // PlayerContainerView.frame 算的那只矩形
            // （fit + naturalSize，8 档逐项真算），弹
            // 幕锚定与之同一公式；旧版按 contentMode
            // 三档近似算，4:3/16:9 等档锚点与实际画面
            // 错位
            return PlayerContainerView.frame(
                fit: fit, videoSize: engine.softwarePresentationSize, box: box
            )
        }
        return PlayerContainerView.frame(
            fit: fit, videoSize: engine.presentationSize, box: box
        )
    }

    /// 弹幕盒子的最终矩形（CI 补丁 2 从 body 的
    /// GeometryReader 闭包抽出）：先按 videoRect 取
    /// 画面矩形，再做横屏控件避让（修复轮 20，条目
    /// 6）——横屏且控件显示时弹幕盒子下移避开顶栏
    /// 胶囊（安全区顶 + 胶囊 44 + 间距 12），不再与
    /// 顶栏叠压；控件隐藏后弹幕回到完整画面矩形。
    /// 中间量全部带显式类型分步算，判断与旧闭包内
    /// 写法逐项等价（避让判据里的高度取下移前的
    /// 原始矩形高，与旧代码同序）
    private func danmakuFrameRect(in baseSize: CGSize) -> CGRect {
        var rect: CGRect = videoRect(in: baseSize)
        let isLandscapeSize: Bool =
            baseSize.width > baseSize.height
        let tallEnough: Bool = rect.height > 160
        let shouldAvoidTopBar: Bool = isLandscapeSize
            && controlsVisible && !locked && tallEnough
        if shouldAvoidTopBar {
            let avoid: CGFloat = windowSafeInsets.top + 56
            // 整值赋回（CI 补丁 3）：CGRect.height 是
            // get-only 计算属性，rect.height -= 在
            // run #56 报「left side of mutating
            // operator isn't mutable」；origin.y 的链式
            // 复合赋值同理一并改掉——先用本地量算出
            // 新的 y 与 height，再整值赋回
            let shiftedY: CGFloat = rect.origin.y + avoid
            let reducedHeight: CGFloat = rect.height - avoid
            rect = CGRect(
                x: rect.origin.x, y: shiftedY,
                width: rect.width, height: reducedHeight
            )
        }
        return rect
    }

    // MARK: 小窗（双内核分发，修复轮 11）

    private func startPiP() {
        // 小窗全链埋点起点（修复轮 18）：点按钮时的
        // 当前内核先落一行，后面接哪个桥的启动请求、
        // possible 与代理回调，断在哪一环一眼可辨
        DiaryStore.shared.add(
            "小窗按钮点击（当前内核：\(engine.activeKernel.displayName)）"
        )
        guard engine.phase == .ready, engine.duration > 0 else {
            DiaryStore.shared.add("小窗启动拦截：引擎未就绪（\(engine.phase)），不开黑窗")
            // 拦截须给用户反馈，旧版只记日记、点了没反应
            showToast("视频还没准备好，稍后再试小窗")
            return
        }
        if engine.activeKernel == .software {
            softwarePipBridge.start()
        } else if pipBridge.isPossible {
            pipBridge.start()
        } else if engine.pipPreparationWorthwhile {
            // 代理条目小窗恒不可用（修复轮 16）：先换
            // 直连条目，桥在 possible 翻真后补启动，
            // 超时由桥给 toast，不再点了没反应
            pipBridge.startWithAssetPreparation()
        } else {
            pipBridge.start()
        }
        showControls()
    }

    /// 真实 window 安全区（修复轮 6）：chrome 的
    /// GeometryReader 自带 ignoresSafeArea，其
    /// proxy.safeAreaInsets 恒为 0——1.4 真机竖屏顶栏
    /// 贴到状态栏上、底部选集条压住 Home 指示条正是
    /// 这个根因。顶栏、底部控件块、选集条与徽章的
    /// 定位一律改读 UIKit key window 的 safeAreaInsets
    /// （不经 SwiftUI 安全区传播，恒为设备真实值；
    /// 取不到窗口时回退为 0，与旧行为一致不崩）
    private var keyWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first
        return scene?.keyWindow
    }

    private var windowSafeInsets: EdgeInsets {
        let ui = keyWindow?.safeAreaInsets ?? .zero
        return EdgeInsets(
            top: ui.top, leading: ui.left,
            bottom: ui.bottom, trailing: ui.right
        )
    }

    /// 窗口尺寸（修复轮 19）：与 windowSafeInsets 同源
    /// （UIKit key window bounds）。控件层布局一律按它
    /// 钉死，不再吃 body ZStack 的协商尺寸——2.0.2 真机
    /// 截图逐元素反推：控件层实际按 ≈540pt 宽布局（视频
    /// 1080 宽 ÷ 2，协商宽被同 ZStack 的播放表面 fitting
    /// 尺寸撑大），402pt 屏上顶/底栏居中后两侧各裁
    /// ≈69pt（标题起点 16pt vs 设计 64pt、集数条左字
    /// 被切、齿轮按钮只剩残片）。取不到窗口时为 .zero，
    /// 调用方回落 GeometryReader 实测值
    private var windowSize: CGSize {
        keyWindow?.bounds.size ?? .zero
    }

    /// 播放表面钉死尺寸的宽/高分量（CI 补丁 2）：
    /// 窗口对应维度有效（> 0）时用它钉死表面（修复
    /// 轮 20 条目 5），无效回落 nil 沿用旧协商行为；
    /// 两维各自独立判断，与 body 里原 .frame 三目逐
    /// 项等价——从 body 抽出单独算，避免同形大表达
    /// 式再压垮类型检查（735 行三目已超时一次）
    private var surfacePinnedWidth: CGFloat? {
        if windowSize.width > 0 { return windowSize.width }
        return nil
    }

    private var surfacePinnedHeight: CGFloat? {
        if windowSize.height > 0 { return windowSize.height }
        return nil
    }

    /// 横屏视频的模糊背景封面（修复轮 18）：会话带了
    /// 剧目封面才有；竖屏下播横屏视频时视频上下的空
    /// 白区透出它（强模糊 + 压暗），竖屏视频铺满全屏
    /// 时它被画面完全盖住、无副作用。无封面回落纯黑
    private var backdropCoverURL: URL? {
        guard let cover = session?.coverURL, !cover.isEmpty else {
            return nil
        }
        return CoverURL.make(cover)
    }

    private var backdropLayer: some View {
        // 上下留白直接留黑（2026-12-09 用户改定）：不渲染模糊填充，省资源冲流畅度
        Color.black.ignoresSafeArea()
    }

    /// 入口封面是否在场（同步安卓 390 首帧前封面
    /// 衔接）：只认内存缓存命中的封面同步直显——
    /// 未命中不为转场新拉图抢取址带宽，照旧黑底；
    /// 失败落页/切集卡在场/切集装载时不在场，
    /// 不与失败页、末帧卡叠双层
    private var entryCoverVisible: Bool {
        guard entryCoverActive,
              engine.phase != .failed,
              episodeCard == nil,
              !switchLoadActive,
              let url = backdropCoverURL else {
            return false
        }
        return CoverImageCache.shared.image(for: url) != nil
    }

    /// 入口封面层：缓存封面铺满 + 压暗 0.45（安卓
    /// 同口径），只垫图不挡手势；首帧交接时淡出，
    /// 画面从封面平滑接到视频，不再黑屏跳变。
    /// 与常驻留白黑底不冲突：本层只活在首帧前
    @ViewBuilder
    private var entryCoverLayer: some View {
        if entryCoverVisible, let url = backdropCoverURL {
            ZStack {
                CoverImageView(url: url, maxPixelSize: 720)
                    .frame(
                        width: surfacePinnedWidth,
                        height: surfacePinnedHeight
                    )
                    .clipped()
                Color.black.opacity(0.45)
            }
            .frame(
                width: surfacePinnedWidth,
                height: surfacePinnedHeight
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// 入口封面淡出撤下（首帧交接/失败落页共用）
    private func dismissEntryCover() {
        guard entryCoverActive else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            entryCoverActive = false
        }
    }

    /// 入口封面交接判定：与切集卡同口径绑首帧
    /// 证据——软件内核 ready ≠ 帧上屏，撤早了只
    /// 剩黑屏；等 kernelHasRenderedFrame，150ms
    /// 轮询、上限约 4 秒兜底撤下。系统内核 ready
    /// 即撤
    private func dismissEntryCoverOnFirstFrame() {
        guard entryCoverActive else { return }
        guard engine.activeKernel == .software,
              let control = engine.softwareControl else {
            dismissEntryCover()
            return
        }
        if control.kernelHasRenderedFrame() {
            dismissEntryCover()
            return
        }
        entryCoverWaitGeneration += 1
        let generation = entryCoverWaitGeneration
        Task {
            for _ in 0..<26 {
                try? await Task.sleep(
                    nanoseconds: 150_000_000)
                guard generation
                        == entryCoverWaitGeneration,
                      entryCoverActive else { return }
                if control.kernelHasRenderedFrame() {
                    break
                }
            }
            guard generation == entryCoverWaitGeneration
            else { return }
            dismissEntryCover()
        }
    }

    /// 播放表面层（CI 补丁 3 从 body 抽出）：body 的
    /// ZStack 表达式过大，类型检查超时在其中游走
    /// （run #54 的 742、#55 的 735、#56 的 780 都在
    /// body 区域）——表面 / 弹幕 / 锁钮三块各自抽成
    /// 独立计算属性单独类型检查，body 只留引用。
    /// 内容与原 body 内写法逐项一致、零行为变化
    @ViewBuilder
    private var surfaceLayer: some View {
        if engine.activeKernel == .software,
           let softwareRequest = engine.softwareRequest {
            // 软件内核表面：只出画面，控件仍走本页
            // 原有的一套（引擎转发到内核）
            SoftwarePlayerSurface(
                request: softwareRequest,
                engine: engine,
                fit: fit,
                muted: engine.effectiveMuted,
                pipBridge: softwarePipBridge
            )
            // 小窗回 App 无画面修复：表面重建代次变化即
            // 强制 SwiftUI 拆除重建表面（新 coordinator
            // 重新 attach），不复用已脱钩的旧表面
            .id(engine.softwareSurfaceEpoch)
            // 表面尺寸钉死窗口（修复轮 20，条目 5 源头
            // 治理）：UIViewRepresentable 的 fitting 尺寸
            // 随视频维度走（1080 宽 → ≈540），不钉死时
            // 容器被撑得比屏宽、居中后画面左右各裁
            // ≈69pt（2.0.3 图 2 横版视频竖屏播左右缺
            // 失）；钉死后容器 = 窗口，.auto 的等比 fit
            // 在屏内完整呈现整幅画面，上下透出模糊
            // 背景。轮 19 的控件层钉死保留不动（双保险）
            .frame(
                width: surfacePinnedWidth,
                height: surfacePinnedHeight
            )
            .ignoresSafeArea()
        } else {
            PlayerLayerView(
                player: engine.player,
                fit: fit,
                videoSize: engine.presentationSize,
                pipBridge: pipBridge
            )
            // 同上（修复轮 20）：系统内核表面同样钉死
            // 窗口尺寸，PlayerContainerView 在真实屏宽
            // 内做等比 fit，不再被协商尺寸撑大裁切
            .frame(
                width: surfacePinnedWidth,
                height: surfacePinnedHeight
            )
            .ignoresSafeArea()
        }
    }

    /// 小窗激活时的页内占位（修复轮 35）：黑底 + 小窗
    /// 图标与文案，盖住仍在渲染的页内表面，消除双显；
    /// 不吃手势（手势层在其上方，且自身也放行）
    private var pipPlaceholderLayer: some View {
        ZStack {
            Color.black
            VStack(spacing: 10) {
                Image(systemName: "pip.enter")
                    .font(.system(size: 34))
                Text("正在小窗播放")
                    .font(.subheadline)
            }
            .foregroundStyle(.white.opacity(0.85))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// 弹幕层（CI 补丁 3 从 body 抽出）：原闭包内的
    /// 基准尺寸 if 赋值处在 run #56 报 780 行类型
    /// 检查超时；抽出单独成属性后，闭包内中间量
    /// 全部显式类型先行——宽 / 高 / 中心先落本地量，
    /// 视图链只引用本地量，不再在修饰符实参里现算
    /// CGRect 成员
    private var danmakuLayer: some View {
        GeometryReader { proxy in
            // 画面矩形按窗口尺寸算（修复轮 20）：proxy
            // 是协商尺寸、会被播放表面撑大，弹幕盒子跟
            // 着出界（2.0.3 图 2 弹幕左右被切同源）
            // 基准尺寸分步取：窗口宽有效用窗口尺寸，
            // 否则用 proxy 实测（取值规则自原三目起
            // 一字未变）。形态用 let + 立即执行闭包
            // （CI 补丁 4）：ViewBuilder 闭包内不许放
            // 赋值语句，补丁 3 的 var + if 赋值在此
            // 报 type '()' cannot conform to 'View'
            let baseSize: CGSize = {
                if windowSize.width > 0 {
                    return windowSize
                }
                return proxy.size
            }()
            // 画面矩形 + 横屏控件避让整段计算已抽
            // 到 danmakuFrameRect（显式返回类型），
            // 闭包内只留取值与渲染
            let danmakuRect: CGRect =
                danmakuFrameRect(in: baseSize)
            let overlayWidth: CGFloat = danmakuRect.width
            let overlayHeight: CGFloat = danmakuRect.height
            let overlayMidX: CGFloat = danmakuRect.midX
            let overlayMidY: CGFloat = danmakuRect.midY
            DanmakuOverlay(
                engine: engine, controller: danmakuController
            )
            .frame(width: overlayWidth, height: overlayHeight)
            .position(x: overlayMidX, y: overlayMidY)
        }
        .ignoresSafeArea()
    }

    /// 切集封面卡层（修复轮 25）：上一集末帧/剧目
    /// 封面打底，卡上零文字零转圈（2.2.1 线 B）；位
    /// 置 = 跟手偏移 + 卡自身基准位移。跟手阶段不吃
    /// 手势（拖动不被抢），定格后吃手势挡住底层滑动
    /// （控件层在其上照常可用，慢切集时返回键是出口）
    @ViewBuilder
    private var episodeSwitchCardLayer: some View {
        if let card = episodeCard {
            ZStack {
                if let snapshot = episodeCardSnapshot {
                    // 末帧打底（优化轮 ⑰）：上一集最后
                    // 一帧定格铺满，新集首帧就绪交接前
                    // 画面不空窗
                    Image(uiImage: snapshot)
                        .resizable()
                        .scaledToFill()
                        .frame(
                            width: surfacePinnedWidth,
                            height: surfacePinnedHeight
                        )
                        .clipped()
                } else if let backdropCoverURL {
                    CoverImageView(
                        url: backdropCoverURL, maxPixelSize: 720
                    )
                    .frame(
                        width: surfacePinnedWidth,
                        height: surfacePinnedHeight
                    )
                    .clipped()
                }
                Color.black.opacity(
                    episodeCardSnapshot == nil && backdropCoverURL == nil
                        ? 1 : 0.38
                )
                // 卡上零文字（2.2.1 线 B，用户点名）：
                // 旧版卡中央有大号集数 + 定格转圈，切
                // 集时「加载中」一类字眼全出自这里——
                // 整段删掉，切集期间卡上只有末帧/封面
                // 打底，不渲染任何文字与转圈
            }
            .frame(
                width: surfacePinnedWidth,
                height: surfacePinnedHeight
            )
            .offset(y: episodeSlideOffset + card.baseOffset)
            .opacity(episodeCardOpacity)
            .allowsHitTesting(episodeCardSettled)
            // 定格卡全屏吃手势挡底层滑动，但点按须转
            // 发唤出控件：取址慢/无超时时控件若已隐藏，
            // 旧版卡上点哪都没反应、返回键也唤不出来，
            // 用户被困在卡上。唤出后 chrome 在卡之上，
            // 返回/上下集照常可用
            .contentShape(Rectangle())
            .onTapGesture { showControls() }
            .ignoresSafeArea()
        }
    }

    /// 锁定态锁钮层（CI 补丁 3 从 body 抽出）：原
    /// 闭包内三处 padding 是「三目 + 算术」嵌在修饰
    /// 符实参里，同属超时风险形状，一并抽出并先把
    /// 三个边距落成显式类型本地量（取值与原三目
    /// 逐项等价）
    @ViewBuilder
    private var lockPeekLayer: some View {
        if locked, lockPeek {
            // 锁定态锁钮位置对齐 Flutter：竖屏页在右上角
            // （安全区顶 + 6、右 12），横屏页在左侧居中；
            // 旧版无定位直接落在屏幕正中，已改
            GeometryReader { proxy in
                let portrait: Bool =
                    proxy.size.height > proxy.size.width
                // 三个边距用 let + 立即执行闭包（CI
                // 补丁 4）：ViewBuilder 闭包内不许放
                // 赋值语句，补丁 3 的 var + if 赋值
                // 在此报 type '()' cannot conform
                // to 'View'；取值与原三目逐项等价——
                // 竖屏 top=安全区顶+6、trailing=12、
                // leading=0；横屏 leading=安全区左
                // +10、余 0
                let topPadding: CGFloat = {
                    if portrait {
                        return windowSafeInsets.top + 6
                    }
                    return 0
                }()
                let trailingPadding: CGFloat = {
                    if portrait {
                        return 12
                    }
                    return 0
                }()
                let leadingPadding: CGFloat = {
                    if portrait {
                        return 0
                    }
                    return windowSafeInsets.leading + 10
                }()
                // 锁钮只占自身尺寸：旧版 frame(maxWidth/Height:.infinity)
                // 把按钮命中区撑满全屏，点哪都像点锁/挡住其它控件
                VStack {
                    if portrait {
                        HStack {
                            Spacer()
                            lockButton(peekOnly: true)
                        }
                        Spacer()
                    } else {
                        Spacer()
                        HStack {
                            lockButton(peekOnly: true)
                            Spacer()
                        }
                        Spacer()
                    }
                }
                .padding(.top, topPadding)
                .padding(.trailing, trailingPadding)
                .padding(.leading, leadingPadding)
            }
            .ignoresSafeArea()
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            backdropLayer
            // 尺寸变化（旋转）时重显控件（修复轮 12，
            // 缺陷「切换横屏后控件消失」）：旧版没有任何
            // 尺寸/方向处理——隐藏计时从最后一次点按起
            // 算、旋转不重置，竖屏点亮控件再转横屏，
            // 计时器在横屏落位后随即到期，主观就是一
            // 横屏控件就没了。尺寸一变就 showControls
            // （显形 + 重新计时），与点按显形同路
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: proxy.size) { _, newSize in
                        // 转屏即取消在途手势（onEnded 可能
                        // 不回调），先复位再走落定显形
                        resetGestureState()
                        // 转屏去抖（修复轮 25）：旋转动画
                        // 期间尺寸逐帧变、每帧 showControls
                        // 会反复重排隐藏计时并牵动整页重
                        // 渲（竖转横卡顿的一环）——改等尺
                        // 寸落定 0.25 秒再显形计时（轮 12
                        // 「转屏后控件消失」的修复保留）
                        sizeSettleWork?.cancel()
                        let work = DispatchWorkItem {
                            rotationSurfaceEpoch += 1
                            showControls()
                            DiaryStore.shared.add(
                                "播放页尺寸落定：\(Int(newSize.width))x\(Int(newSize.height))"
                            )
                        }
                        sizeSettleWork = work
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 0.25, execute: work
                        )
                    }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            // 播放表面 + 弹幕（修复轮 25）：切集滑动效
            // 时整组跟手/滑出，偏移只作用这一组；控件
            // 层钉死窗口的既有布局不跟随、不受影响
            Group {
                surfaceLayer
                    .id(rotationSurfaceEpoch)

                // 弹幕层在画面之上、手势层之下（弹幕不吃手势）；
                // 无弹幕数据源或开关关闭时自身不渲染。
                // 锚定（修复轮 11）：旧版弹幕层铺满全屏，竖屏
                // letterbox 时弹幕飘进上下黑边（真机截图里压
                // 到标题栏上方）。对齐 Flutter danmaku_overlay
                // ——弹幕盒子就是视频画面矩形：系统内核与
                // 软件内核都按 PlayerContainerView.frame
                // 同一公式（fit + 自然尺寸）算（2.3.5，
                // Q4：软件侧不再按 contentMode 三档近
                // 似）。尺寸未知时回退全屏（与旧行为一
                // 致，不丢弹幕）
                danmakuLayer
            }
            .offset(y: episodeSlideOffset)

            // 进播放封面衔接（同步安卓 390）：首帧前
            // 缓存封面压暗垫在表面之上、手势层之下，
            // fullScreenCover 滑入看到的是封面不是
            // 黑屏，首帧到淡出交接
            entryCoverLayer

            // 小窗双显修复（修复轮 35）：小窗激活时页内
            // 表面仍在渲染（软件内核旁路喂帧的设计下，
            // 页内表面没人熄），与浮窗同播一幅画——盖
            // 一层占位把页内这幅挡住，只留浮窗；关窗
            // （isActive 落假）即自动撤下
            if pipBridge.isActive || softwarePipBridge.isActive {
                pipPlaceholderLayer
            }

            gestureSurface

            episodeSwitchCardLayer

            centerOverlays

            if engine.isPaused, engine.phase == .ready, !locked,
               !autoAdvancing {
                pausedMark
            }
            badges
            // 控件层置顶：暂停标记/徽章的全屏容器曾盖在
            // chrome 之上，控件看得见却点不动（锁/全屏失效）
            if controlsVisible || controlsGraceActive,
               !locked, engine.phase != .failed {
                chrome
                    // 自动隐藏宽限期透明但仍可点（见
                    // controlsGraceActive）；显形时不透明
                    .opacity(controlsVisible ? 1 : 0)
                    .zIndex(2)
                    // 显隐淡入淡出（优化轮 ㉒）：与
                    // showControls/hideControls 的基线
                    // 动画配套，chrome 不再硬切
                    .transition(.opacity)
            }
            lockPeekLayer
                .zIndex(3)
                // 锁定态锁钮显隐淡入淡出（与控件
                // chrome 同基线），不再硬切
                .transition(.opacity)

            if let secondaryPanel {
                secondaryPanelView(secondaryPanel)
                    .zIndex(10)
                    .transition(.opacity)
            }

            SystemVolumeView()
                .allowsHitTesting(false)
                .frame(width: 1, height: 1)
                .opacity(0.02)
        }
        .statusBarHidden(true)
        .coverSwipeBack()
        // 白屏兜底（修复轮 29）：播放页恒深色 + 黑底
        // 兜底——盖呈现的首帧布局未稳时也不许露出浅
        // 色空白（详情页点继续播放「白屏」截图对策）
        .preferredColorScheme(.dark)
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $showSettings) {
            PlaybackSettingsSheet(
                engine: engine,
                danmakuController: danmakuController,
                qualityOptions: allQualityOptions(
                    for: qualityRequest
                ),
                currentSpeed: currentSpeed,
                fit: fit,
                eqBrightness: $eqBrightness,
                eqContrast: $eqContrast,
                eqSaturation: $eqSaturation,
                sleepLabel: sleepSectionLabel,
                sleepSelection: sleepSelection,
                onSpeed: { speed in
                    applySpeedChoice(speed)
                },
                onQuality: { variant in switchQuality(variant) },
                onFit: { fitOverride = $0 },
                onScreenshot: { await takeScreenshot() },
                onSleep: { raw in applySleepSelection(raw) },
                onPiP: { startPiP() },
                onLock: {
                    showSettings = false
                    setLocked(true)
                }
            )
            // 面板收紧（优化轮 ⑳）：倍速/清晰度/画面
            // 比例改胶囊后首屏内容大幅变矮，初始档位
            // 由 .medium 降到 0.45 高，其余区段上滑
            // 到 .large 看全
            .presentationDetents([.fraction(0.45), .large])
            .onAppear {
                Haptics.tap()
                loadSharedVariantsIfNeeded()
            }
        }
        .sheet(isPresented: $showEpisodes) {
            EpisodeGridSheet(
                labels: session?.episodeLabels ?? [],
                current: session?.index ?? 0
            ) { index in
                showEpisodes = false
                Task { await selectEpisode(index) }
            }
            .presentationDetents([.medium, .large])
            .onAppear { Haptics.tap() }
        }
        // 流量播放提醒确认（改动14）：确认才继续
        // start 取址装载；取消直接返回上一页
        .alert(
            "正在使用移动网络",
            isPresented: $showCellularConfirm
        ) {
            Button("继续播放") {
                cellularConfirmed = true
                start()
            }
            Button("取消", role: .cancel) { dismiss() }
        } message: {
            Text("当前为蜂窝网络，播放会消耗流量。")
        }
        .onAppear {
            // 创建留痕（2.2.12，原在 init，见该处注释）：
            // 只在真正挂载时记一次；标题取当前集（切集
            // 后 currentRequest 已更新），打开时
            // currentRequest 尚为空则用打开请求——创建
            // 时刻它就是当前集。白屏二分定位仍成立：
            // 有本行 = 页面已挂载，无本行 = 卡在建页到
            // 出现之前（与 start() 的「播放页打开」成对）
            if !didLogPageCreated {
                didLogPageCreated = true
                DiaryStore.shared.add("播放页已创建：《\(activeRequest.title)》")
            }
            // EQ 滑杆与引擎存值对齐：引擎跨播放页保留
            // EQ 并在装载/切内核时重应用，本页 @State
            // 恒从 0 起——不对齐则重进页面滑杆显示 0
            // 而画面带 EQ，拖任一杆还会把另两杆的存值
            // 一并清零。引擎是唯一真值，入页即同步
            let storedEQ = engine.currentEQ
            eqBrightness = storedEQ.brightness
            eqContrast = storedEQ.contrast
            eqSaturation = storedEQ.saturation
            // 页面在场标记（2.2.13，缺陷 2）：与
            // onDisappear 的 notePlayerPageExited 成对，
            // failNow 据此拦页面已退出后的后台落页
            // 音量均衡全内核：系统+软件内核同上限
            engine.applyVolumeNormalize(
                appearance.volumeNormalize)
            // 播放方向设置消费点（改动21）
            applyPlaybackOrientation()
            engine.notePlayerPageEntered()
            isOnScreen = true
            if !countedOnScreen {
                countedOnScreen = true
                PlaybackKeepAlive.shared.notePlayerAppeared()
            }
            // 回到播放界面小窗即刻消失（应用内小窗规
            // 则）：本页小窗（离场时启动、浮在其他界
            // 面）与旧页托管小窗一并收起，续播回本页
            if pipBridge.isActiveOrStarting {
                DiaryStore.shared.add(
                    "回到播放界面：收起应用内小窗，页内续播")
                pipBridge.stop()
            }
            if softwarePipBridge.isActiveOrStarting {
                DiaryStore.shared.add(
                    "回到播放界面：收起应用内小窗，页内续播（软件内核）")
                softwarePipBridge.stop()
            }
            PlaybackKeepAlive.shared
                .stopAdoptedPiPForPlayerReturn(
                    excludingSystem: pipBridge,
                    excludingSoftware: softwarePipBridge
                )
            applyDefaultSleepIfNeeded()
            start()
            resumeCheckIfNeeded(source: "回播放界面收窗续播")
            scheduleDeferredResumeCheck()
        }
        .onDisappear {
            // 退出立即落历史+推（159；小窗续播时
            // 周期推还会继续，不冲突）
            saveProgressNow()
            isOnScreen = false
            // 离场后仍有播放页在屏 = 本页被新播放页替
            // 代：不启动、不托管小窗（浮窗会盖住新播
            // 放页，截图遮挡即此），已成窗的直接收起
            let remainingPlayers = countedOnScreen
                ? PlaybackKeepAlive.shared.notePlayerDisappeared()
                : PlaybackKeepAlive.shared.playerOnScreenCount
            countedOnScreen = false
            // 应用内小窗（用户规则）：播放中离开播放
            // 界面（退详情/切页签等，仍在应用内）手动
            // 启动小窗浮在其他界面继续播，引擎交托管；
            // 回播放界面 onAppear 即刻收窗续播。推荐流
            // 本身不建桥、不自动弹（93 规则不变）；暂
            // 停/未就绪/自动小窗关时不启动，走原关停
            let wantsInAppPiP = remainingPlayers == 0
                && settings.autoPictureInPicture
                && !engine.isPaused && engine.phase == .ready
                && !pipBridge.isActiveOrStarting
                && !softwarePipBridge.isActiveOrStarting
            if wantsInAppPiP {
                DiaryStore.shared.add(
                    "离开播放界面：启动应用内小窗继续播")
                if engine.activeKernel == .software {
                    softwarePipBridge.start(manual: false)
                } else if pipBridge.isPossible {
                    pipBridge.start(manual: false)
                } else if engine.pipPreparationWorthwhile {
                    pipBridge.startWithAssetPreparation()
                } else {
                    pipBridge.start(manual: false)
                }
            }
            // 离开播放界面关自动小窗（小窗规则）：小窗
            // 已在播/启动中时不关（托管续播，关标志无
            // 意义且可能干扰恢复）；未在播时两个桥自
            // 动标志与引擎静默换直连一并关，退回推荐
            // 流/详情后回桌面不弹小窗
            if !pipBridge.isActiveOrStarting,
               !softwarePipBridge.isActiveOrStarting {
                pipBridge.autoStartEnabled = false
                softwarePipBridge.autoStartEnabled = false
                engine.pipAutoEnabled = false
            }
            initialResolveTask?.cancel()
            loadingWatchdog?.cancel()
            deferredResumeCheck?.cancel()
            // 灵动岛活动与锁屏正在播放随页收尾（修复
            // 轮 29）；小窗托管续播时不收——岛要陪后台
            // 播放存续，页面退出不等于播放结束
            if !pipBridge.isActiveOrStarting,
               !softwarePipBridge.isActiveOrStarting {
                activityManager.end()
            }
            engine.onSoftwarePiPActivity = nil
            engine.notePlayerPageExited()
            if settings.keepScreenAwake {
                UIApplication.shared.isIdleTimerDisabled = false
            }
            // 切集影子随页释放（2.2.6 线 2）：小窗托
            // 管路径下引擎不关停，影子也必须放——待命
            // 打开不许跟着托管续命白占解码器
            engine.releaseEpisodeShadow(reason: "退出播放页")
            if remainingPlayers > 0 {
                if pipBridge.isActiveOrStarting {
                    DiaryStore.shared.add(
                        "已有播放页在屏：收起旧页小窗不托管")
                    pipBridge.stop()
                }
                if softwarePipBridge.isActiveOrStarting {
                    DiaryStore.shared.add(
                        "已有播放页在屏：收起旧页小窗不托管（软件内核）")
                    softwarePipBridge.stop()
                }
            } else {
                if pipBridge.isActiveOrStarting {
                    PlaybackKeepAlive.shared.adopt(
                        engine, bridge: pipBridge,
                        activityManager: activityManager)
                }
                if softwarePipBridge.isActiveOrStarting {
                    PlaybackKeepAlive.shared.adoptSoftware(
                        engine, bridge: softwarePipBridge,
                        activityManager: activityManager
                    )
                }
            }
            // 非小窗路径显式关停引擎（修复轮 15，返回
            // 闪退候选 3）：停播、卸条目、失效观察者、
            // 关停资源代理，不再靠销毁顺序兜底
            if !pipBridge.isActiveOrStarting,
               !softwarePipBridge.isActiveOrStarting {
                engine.shutdown()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // 延迟复查的取消口径（2.2.4 线 B 收窄）：
            // 不再每次场景变化无条件取消——只在页面
            // 消失（onDisappear）或被更新一次前台事件
            // 排的新复查取代时取消（排程函数内部先撤
            // 旧的）；退后台时还挂着的复查到点会因
            // scenePhase 守卫自行落空，不必在此先撤
            // 切后台自动小窗（修复轮 12）：主链路是两个
            // 桥上按设置同步的 canStartPictureInPicture
            // AutomaticallyFromInline（系统在转场中启动，
            // 时机可靠）；这里的手动 start 只作兜底——
            // 自动链路没接管时（如标志刚同步）在
            // .background 时点再试一次，已在小窗中时
            // 重复 start 是无操作。PiP 不可用/未开启时
            // 什么都不做：播放不暂停，后台靠音频模式
            // 续声（与旧版降级一致）
            // 修复轮 13：兜底不以小窗 possible 为门槛
            // ——该值在软件内核链路上不可靠（见
            // SoftwarePiPBridge 类头注释），作门槛等于
            // 永远不试；改走桥的静默启动（manual=false，
            // 失败只记日记、不弹 toast）。2.3.5 Q5：
            // possible 既不可靠，按钮也不再拿它做半透
            // 明，成败统一由点击后的桥 toast 反馈
            // 恢复链计时接线（2.2.5 线 A）：退后台冻
            // 结恢复链的 75 秒时限、回前台结算扣除；
            // 只喂引擎记账，不动本处既有分支与延迟
            // 复查的取消口径
            // 离开 active（inactive/background）即取消
            // 在途手势并复位，防 boost/drag 卡死
            if phase != .active {
                resetGestureState()
            }
            if phase == .background {
                engine.noteAppBackgrounded()
            }
            // 后台播放总开关（2.2.4 线 B）：关时退后
            // 台直接带意图暂停并跳过下方小窗兜底，回
            // 来保持暂停；开时走既有兜底逻辑分毫不动
            // 自动小窗独立于后台播放开关（181）：
            // 旧版后台播放关就先 pause，自动小窗
            // 兜底又要求后台播放开+未暂停，自动
            // 小窗被连带禁用。开自动小窗时不暂停、
            // 让小窗接管；两者都关才退后台暂停
            if phase == .background,
               !settings.backgroundPlaybackEnabled,
               !settings.autoPictureInPicture {
                DiaryStore.shared.add("后台播放已关：退后台暂停")
                engine.pause()
            }
            if phase == .background,
               settings.backgroundPlaybackEnabled,
               !engine.isPaused {
                // 退后台当刻把岛/锁屏置播放态：后台
                // currentTime 可能不再推进，靠它同步会
                // 让岛冻在旧态
                activityManager.update(
                    isPlaying: true,
                    elapsed: engine.currentTime,
                    duration: engine.duration,
                    episodeLabel: activityEpisodeLabel
                )
            }
            if phase == .background,
               isOnScreen,
               settings.autoPictureInPicture,
               !engine.isPaused {
                if engine.activeKernel == .software {
                    softwarePipBridge.start(manual: false)
                } else {
                    pipBridge.start(manual: false)
                }
            }
            // 回前台恢复（修复轮 29）：旧版只管去后台
            // 的自动小窗，回来无人管——切后台/熄屏后
            // 引擎被系统停住或卸空就再也播不了
            if phase == .active {
                engine.noteAppForegrounded()
                // 回前台且播放页在屏：小窗不该再浮着遮
                // 挡播放页（回桌面成窗后点图标/点窗回
                // 来，旧版只跳过恢复检查、窗一直盖着）。
                // 立即收 + 0.8 秒复查迟到补启的窗；手
                // 动点小窗不触发场景变化，不受影响
                if isOnScreen {
                    collapsePiPOverPlayer(source: "回前台")
                    Task {
                        try? await Task.sleep(nanoseconds: 800_000_000)
                        guard isOnScreen, scenePhase == .active
                        else { return }
                        collapsePiPOverPlayer(source: "回前台复查")
                    }
                }
                recoverAfterBackground()
            }
        }
        // 点灵动岛/锁屏横幅回播放（2.3.0，症状 6）：岛
        // 带 widgetURL lvguo://now-playing，点岛即回到
        // 本播放页（页仍在呈现时本修饰符接住；页已退
        // 出时岛早已收掉，点岛只回 App、由推荐流闸门
        // 接管）。只记点岛行 + 挂延迟复查作续播兜底，
        // 不在这里直接重装——scenePhase 回前台恢复已
        // 跑过一遍，直接重装会与它重复 load
        .onOpenURL { url in
            // 只认在屏页/真在播引擎（日记 311）：残留
            // 在导航栈与各页签里的旧播放页会同时收到
            // 同一次点岛 URL，同秒刷多条不同剧名、还
            // 各自排续播复查可能误续旧引擎。合格者再
            // 经全局认领去重，一次点岛只处理一页
            guard url.scheme == "lvguo",
                  url.host == "now-playing",
                  isOnScreen || engine.isPlaying,
                  PlaybackActivityManager.claimIslandReturn()
            else { return }
            DiaryStore.shared.add(
                "点岛回播：回到播放页《\(activeRequest.title)》"
                    + "（引擎 \(engine.phase) · 位置 \(safeSecondsInt(engine.currentTime)) 秒）"
            )
            scheduleDeferredResumeCheck()
        }
        // 小窗落定补续播（2.2.2 线 A）：回前台那刻小
        // 窗未落定、恢复被跳过时，桥的 isActive 翻假
        // 就是落定信号——页面还在前台就立即补一次
        // 轻量续播检查（与延迟复查共用同一判据，
        // play() 幂等，两道都触发也无妨）
        .onChange(of: softwarePipBridge.isActive) { _, active in
            engine.pictureInPictureActive =
                active || pipBridge.isActive
            // 非手动小窗在播放页前台成窗（自动/补启迟
            // 到）即收起，不遮挡播放页；手动窗放行
            if active, isOnScreen, scenePhase == .active,
               !softwarePipBridge.lastStartWasManual {
                DiaryStore.shared.add(
                    "播放页前台非手动小窗成窗：收起不遮挡（软件内核）")
                softwarePipBridge.stop()
            }
            if !active, scenePhase == .active,
               !pipBridge.isActive {
                resumeCheckIfNeeded(source: "回前台补续播（小窗落定）")
                scheduleDeferredResumeCheck()
            }
        }
        .onChange(of: pipBridge.isActive) { _, active in
            engine.pictureInPictureActive =
                active || softwarePipBridge.isActive
            if active, isOnScreen, scenePhase == .active,
               !pipBridge.lastStartWasManual {
                DiaryStore.shared.add(
                    "播放页前台非手动小窗成窗：收起不遮挡")
                pipBridge.stop()
            }
            if !active, scenePhase == .active,
               !softwarePipBridge.isActive {
                resumeCheckIfNeeded(source: "回前台补续播（小窗落定）")
                scheduleDeferredResumeCheck()
            }
        }
        .onChange(of: engine.phase) { _, phase in
            // 切集装载落定即清旗（2.2.1 线 B）：离开
            // 加载态后中央浮层的冷启动文案恢复原样
            if phase != .loading { switchLoadActive = false }
            // 切集卡收尾（修复轮 25）：新集首帧就绪 →
            // 封面卡淡出交接；落失败 → 立即撤卡走失败
            // 页。顺带在每次就绪后预解析相邻集（修复
            // 轮 25 切集提速：命中缓存时切集跳过取址）
            if phase == .ready {
                confirmPendingQualityToast()
                // 交接绑首帧证据（优化轮 ⑰）：软件内
                // 核 ready ≠ 帧上屏，见 dismissCardOnFirstFrame
                dismissCardOnFirstFrame()
                // 入口封面同口径等首帧证据再淡出
                dismissEntryCoverOnFirstFrame()
                prefetchNeighborEpisodes()
            } else if phase == .failed {
                pendingQualityToast = nil
                // 失败落页撤入口封面，不盖失败页
                entryCoverWaitGeneration += 1
                entryCoverActive = false
                clearEpisodeCard()
                // 终局失败关小窗（2.2.21，B3）：链已走
                // 完预算落失败页，流已死——活动中的小
                // 窗再留着就是一只黑屏僵尸（#76/#77：
                // 失败页 13:50:13.2 后小窗仍挂着，无帧
                // + 无限区间 → 黑屏 +「直播」角标 + 停
                // 止钮）；待启动/延迟补启由 stop() 一
                // 并取消，死流不许再开小窗
                if softwarePipBridge.isActive {
                    DiaryStore.shared.add(
                        "终局失败关小窗：失败页已落，停止活动中的软件小窗"
                    )
                    softwarePipBridge.stop()
                }
            }
            // 加载看门狗（修复轮 29）：进加载态开始计
            // 时，落定（ready/failed）或回 idle 即撤
            if phase == .loading {
                armLoadingWatchdog()
            } else {
                cancelLoadingWatchdog()
            }
        }
        .onChange(of: settings.autoPictureInPicture) { _, enabled in
            // 自动小窗只限播放界面在场（小窗规则）
            let gated = enabled && isOnScreen
            pipBridge.autoStartEnabled = gated
            softwarePipBridge.autoStartEnabled = gated
            // 引擎侧静默换直连的开关同步（修复轮 16）
            engine.pipAutoEnabled = gated
        }
        .onChange(of: showSettings) { _, presented in
            // 面板关掉后重新计控件隐藏（修复轮 11 第 3 项）
            if !presented { showControls() }
        }
        .onChange(of: showEpisodes) { _, presented in
            if !presented { showControls() }
        }
        // 播放/暂停翻转只记交互时刻、不整表重排计时
        // （修复轮 15）：旧版每次翻转都 cancel + 新建
        // 5 秒计时，卡顿恢复等引擎侧翻转会把隐藏时点
        // 反复推后或提前；现隐藏时点只由统一判据决定
        .onChange(of: engine.isPlaying) { _, _ in
            noteControlsInteraction()
            // 岛暂停同步（2.3.0，症状 4 H4）：播放态翻
            // 转立即同步岛——currentTime 冻住（停滞/
            // 失败）时岛不再冻在旧态。管理器内有同秒
            // 去重与播放态变化放行，不刷屏
            activityManager.update(
                isPlaying: engine.isPlaying,
                elapsed: engine.currentTime,
                duration: engine.duration,
                episodeLabel: activityEpisodeLabel
            )
        }
        // 灵动岛 / 锁屏进度同步（修复轮 29）：秒数变
        // 化才实质刷新（管理器内有同秒去重），集数
        // 与播放态随同带上
        .onChange(of: engine.currentTime) { _, time in
            activityManager.update(
                isPlaying: engine.isPlaying, elapsed: time,
                duration: engine.duration,
                episodeLabel: activityEpisodeLabel
            )
        }
        .onChange(of: danmakuPreferences.enabled) { _, enabled in
            // build263：关弹幕立即清、开弹幕重新加载
            // （旧版关着也拉取，开后要等切集才有）
            if enabled {
                loadDanmaku()
            } else {
                danmakuDelayTask?.cancel()
                danmakuDelayTask = nil
                danmakuController.reset()
            }
        }
        .onChange(of: danmakuPreferences.words) { _, _ in
            danmakuController.reprocess(preferences: danmakuPreferences)
        }
        .onChange(of: danmakuPreferences.merge) { _, _ in
            danmakuController.reprocess(preferences: danmakuPreferences)
        }
    }

    /// 集数标签归一（优化轮 ⑯）：各来源的
    /// episodeLabels 格式不一——模块的 currentEpisode
    /// 原样字符串可能已是「第 190 集」或
    /// 「第 190 集 标题」、历史来源是纯数字。此前三处拼装无条件再包一层
    /// 「第…集」，与已带包裹的标签叠成「第 第 190
    /// 集 集」。这里统一拆解重拼：已带「第…集」包
    /// 裹的取其中数字与「集」后后缀、只留一对；纯
    /// 数字包一对；其余文本（文件名等）原样返回
    private static func episodeDisplayText(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return text }
        if text.hasPrefix("第") {
            let rest = text.dropFirst()
                .trimmingCharacters(in: .whitespaces)
            let digits = rest.prefix(while: { $0.isNumber })
            if !digits.isEmpty {
                var tail = rest.dropFirst(digits.count)
                    .trimmingCharacters(in: .whitespaces)
                if tail.hasPrefix("集") {
                    tail = tail.dropFirst()
                        .trimmingCharacters(in: .whitespaces)
                    let base = "第 \(digits) 集"
                    return tail.isEmpty ? base : "\(base) \(tail)"
                }
            }
            // 「第」开头但拆不出数字 + 集：本身已是完整
            // 标签，原样返回不再加包
            return text
        }
        if text.allSatisfy({ $0.isNumber }) {
            return "第 \(text) 集"
        }
        return text
    }

    /// 灵动岛 / 锁屏用的当前集标签（修复轮 29）：
    /// 无会话（文件播放等）时为空
    private var activityEpisodeLabel: String {
        Self.episodeLabelText(for: session)
    }

    /// 集数标签现取（2.3.0，症状 6 H3）：按当前会话
    /// index 现算，供小窗关闭重建岛时用——不用 start()
    /// 捕获的旧标签
    private static func episodeLabelText(
        for session: PlaybackSession?
    ) -> String {
        guard let session else { return "" }
        if session.episodeLabels.indices.contains(session.index) {
            return Self.episodeDisplayText(
                session.episodeLabels[session.index]
            )
        }
        return "第 \(session.index + 1) 集"
    }

    // MARK: 生命周期

    private func start() {
        // 流量播放提醒蜂窝门（改动14）：首次进页、
        // 开关开、非本地文件时，先查当前网络——
        // 蜂窝则弹确认并暂缓整个 start（不取址、
        // 不装载、不耗流量），确认后 cellularConfirmed
        // 置位重走 start；Wi-Fi/查不到直接放行。
        // 本地文件与已确认/已启动的恢复路径不拦
        if !didStart, cellularPlayReminder,
           !cellularConfirmed, !request.isLocal {
            guard !cellularGateChecking else { return }
            cellularGateChecking = true
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [self] path in
                monitor.cancel()
                let cellular = path.status == .satisfied
                    && path.usesInterfaceType(.cellular)
                    && !path.usesInterfaceType(.wifi)
                Task { @MainActor in
                    cellularGateChecking = false
                    if cellular {
                        DiaryStore.shared.add(
                            "流量播放提醒：蜂窝网络，播放前待确认"
                        )
                        showCellularConfirm = true
                    } else {
                        cellularConfirmed = true
                        start()
                    }
                }
            }
            monitor.start(
                queue: DispatchQueue(label: "lvguo.cellular.gate")
            )
            // 查网兜底：1.5 秒没回路径就放行，不许
            // 提醒功能把正常起播卡死
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 1.5
            ) { [self] in
                guard cellularGateChecking else { return }
                monitor.cancel()
                cellularGateChecking = false
                cellularConfirmed = true
                start()
            }
            return
        }
        // 恢复防重入（优化轮 ㉕㉑）：小窗恢复/前台回
        // 归可能让 onAppear 重跑 start——同一页第二
        // 次只同步小窗设置，绝不重走取址/变体门控/
        // 内核打开全链（那正是恢复时卡「正在检查可
        // 用变体」、位置归零的来源）
        if didStart {
            pipBridge.autoStartEnabled =
            settings.autoPictureInPicture && isOnScreen
            softwarePipBridge.autoStartEnabled
                = settings.autoPictureInPicture && isOnScreen
            engine.pipAutoEnabled =
                settings.autoPictureInPicture && isOnScreen
            DiaryStore.shared.add("播放页恢复：start 防重入，跳过重载")
            return
        }
        didStart = true
        // 打开留痕（修复轮 32）：与详情页「点播放」一
        // 条成对——有前者没后者 = 冻在页面打开之前
        DiaryStore.shared.add("播放页打开：《\(request.title)》")
        PlaybackEngine.configureAudioSession()
        // 自动小窗标志以本 App 设置为准同步到两个桥
        // （修复轮 12）：系统内核靠它走标准自动链路；
        // 软件内核侧桥会在每次重新接管时补上
        pipBridge.autoStartEnabled =
            settings.autoPictureInPicture && isOnScreen
        softwarePipBridge.autoStartEnabled =
            settings.autoPictureInPicture && isOnScreen
        softwarePipBridge.onFailed = { message in
            showToast(message)
        }
        pipBridge.onFailed = { message in
            showToast(message)
        }
        // 终局失败关小窗/清岛（2.3.0，症状 4 H1）：引擎
        // 侧 failNow 即停桥——页面挂起时失败变化不经过
        // 页面 .onChange(phase)，只靠 B3 会留僵尸小窗。
        // 只抓桥与活动管理器（StateObject 本体），不抓
        // 页面结构，不成环
        engine.onTerminalFailure = {
            [softwarePipBridge, pipBridge, activityManager] in
            if softwarePipBridge.isActiveOrStarting
                || pipBridge.isActiveOrStarting {
                DiaryStore.shared.add(
                    "终局失败关小窗：引擎侧失败即停桥"
                )
            }
            // 两桥都 stop（含启动在途/待启动/自动重试），
            // 不给死流留迟到成窗的机会
            if softwarePipBridge.isActiveOrStarting {
                softwarePipBridge.stop()
            }
            if pipBridge.isActiveOrStarting {
                pipBridge.stop()
            }
            activityManager.markPaused()
        }
        // 小窗换直连准备钩子（修复轮 16）：桥在手动启动
        // 不可用时请引擎把代理条目换成直连条目，就绪后
        // 回桥补启动（弱捕获防桥↔闭包成环）
        pipBridge.onNeedsDirectAsset = { [weak engine, weak pipBridge] in
            engine?.switchToDirectAssetForPiP {
                pipBridge?.pipDirectAssetReady()
            }
        }
        // 补启作废校验注入（2.2.16）：两个桥共用引擎
        // 的合成代次取样（装载/恢复接管任一推进即变
        // 值）；软件桥另注入页内呈上取样（渲染视图已
        // 入窗在屏 = 用户正看着播放页）；系统桥的呈上
        // 取样走它自己的宿主视图入窗（PlayerLayerView
        // 注入 hostView），不在这里
        pipBridge.deferredGenerationProvider = { [weak engine] in
            engine?.deferredStartGenerationToken ?? 0
        }
        softwarePipBridge.deferredGenerationProvider
            = { [weak engine] in
                engine?.deferredStartGenerationToken ?? 0
            }
        softwarePipBridge.deferredPresentedProvider
            = { [weak engine] in
                engine?.softwareControl?.kernelIsPresented()
                    ?? false
            }
        engine.pipAutoEnabled =
            settings.autoPictureInPicture && isOnScreen
        engine.playbackRate = Float(currentSpeed)
        engine.outroThreshold = settings.autoAdvance
            ? Double(settings.skipOutroSeconds) : 0
        // build263：按 startMuted 无条件复位静音
        // 出口（旧版只置真不置假，引擎被影子临时
        // 静音污染后进播放页整段无声）
        engine.setMuted(settings.startMuted)
        if settings.keepScreenAwake {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        wireEngine()
        // 播放开始建记录+立即推（159）：起始位置
        // 即最后观看，零进度也建
        if let session {
            let startPos = effectiveRequest(request).startPosition
            if let immediate = session.onImmediateProgress {
                immediate(session, startPos, 0)
            } else {
                session.onProgress?(session, startPos, 0)
            }
        }
        // 灵动岛 / 锁屏正在播放（修复轮 29）：挂引擎
        // 并起活动，标题用会话剧名（无会话时用请求
        // 标题，文件播放同理）
        activityManager.attach(engine: engine)
        // 锁屏上下集（181）：有原生 handler 或
        // 网页兜底才启用命令
        if session?.onNext != nil
            || session?.onEpisodeWebFallback != nil {
            activityManager.onNextEpisode = {
                Task { await switchEpisode(previous: false) }
            }
        }
        if session?.onPrevious != nil
            || session?.onEpisodeWebFallback != nil {
            activityManager.onPreviousEpisode = {
                Task { await switchEpisode(previous: true) }
            }
        }
        activityManager.begin(
            title: session?.displayTitle ?? request.title,
            episodeLabel: activityEpisodeLabel
        )
        // 小窗期间关灵动岛、小窗关闭再恢复（优化轮 ㉗）：
        // 活动状态由引擎经软件小窗桥回调过来；页面
        // 退出时清掉回调——小窗关闭的恢复只对仍在的
        // 页面生效，已退出的页不再重建活动
        // 注意：PlayerPage 是 struct，不能 [weak self]
        // （CI #88 报错点）。闭包只用到活动管理器与
        // 会话/请求/集数标签，显式抓值即可；活动管理
        // 器对引擎是弱引用，不成环
        engine.onSoftwarePiPActivity = {
            [activityManager, session, request] active in
            if active {
                // 小窗期间保留灵动岛（用户定：灵动岛保持
                // 后台播放）；旧版关岛后后台再 begin 可能
                // 被系统拒，岛就此消失
                DiaryStore.shared.add("小窗期间灵动岛活动保留")
            } else {
                // 集数标签现取（2.3.0，症状 6 H3）：旧版
                // 用 start() 时捕获的标签，切集/失败后岛
                // 仍显示旧集。会话是 class，index 是现值，
                // 按当前 index 现算
                activityManager.begin(
                    title: session?.displayTitle ?? request.title,
                    episodeLabel: Self.episodeLabelText(for: session)
                )
                DiaryStore.shared.add("小窗关闭：灵动岛活动已恢复")
            }
        }
        if let initialResolve {
            // 延迟首播（修复轮 26）：页已推入，先出加载
            // 态（封面背景 + 转圈），取址在页内完成；
            // 取不到 → 失败页（带返回），不回入口页报错
            initialResolving = true
            armLoadingWatchdog()
            initialResolveTask = Task {
                var outcome = await resolveWithTimeout(initialResolve)
                // 首播取址自动重试一次（修复轮 34）：模块
                // 取流是间歇性的（同一集重试几次又能通，
                // 403/设备注册皆然），馈流首开早有自动重
                // 试、页内取址一直没有——失败或超时先自
                // 动再试一次（隔 1.5 秒、看门狗重新计
                // 时），两次都不行才落失败页
                var firstTrySucceeded = false
                if case .resolved = outcome { firstTrySucceeded = true }
                if !firstTrySucceeded, !Task.isCancelled {
                    DiaryStore.shared.add("播放页首播取址未成，自动重试一次")
                    armLoadingWatchdog()
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if !Task.isCancelled {
                        outcome = await resolveWithTimeout(initialResolve)
                    }
                }
                guard !Task.isCancelled else { return }
                initialResolving = false
                switch outcome {
                case .resolved(let resolved):
                    currentRequest = resolved
                    // 出声仲裁（2.2.16）：起播出声前先
                    // 让其他正在出声的引擎让位
                    engine.claimAudibleFocus()
                    engine.load(effectiveRequest(resolved), autoplay: true)
                    loadDanmaku()
                case .failed:
                    engine.failInitialLoad(
                        message: session?.lastError ?? "这一集加载失败",
                        locked: session?.lastLockedEpisode
                    )
                case .timedOut:
                    DiaryStore.shared.add("播放页取址 20 秒硬超时，落失败页")
                    engine.failInitialLoad(
                        message: "取址超时（20 秒），请点重试"
                    )
                }
            }
        } else {
            // 出声仲裁（2.2.16）：起播出声前先让其他
            // 正在出声的引擎让位
            engine.claimAudibleFocus()
            engine.load(effectiveRequest(request), autoplay: true)
            loadDanmaku()
        }
        scheduleControlsHide()
    }

    /// 加载看门狗（修复轮 29）：30 秒到点时若仍在加
    /// 载态（页内取址未回 / 引擎还停在 .loading 的
    /// 变体检查等阶段），记日记并强制落失败页（有
    /// 重试与返回出口），不再无限转圈等人。
    /// 恢复链让路（2.2.7 修复 1）：引擎恢复链全程
    /// phase 恒 .loading、链内重开同值赋值不触发
    /// onChange，本看门狗的 30 秒墙钟永不重置——旧
    /// 版链启动仅 30 秒、75 秒活跃预算远未用完就被
    /// 这里抢先落页并顺手取消恢复链（真机坐实）。
    /// 现在落锤前先判链状态：链仍在预算内活跃就重
    /// 新武装续等，链自己的结论（成功落定撤狗 / 耗
    /// 尽自落失败页）优先；取址阶段链未启动，照旧
    private func armLoadingWatchdog() {
        loadingWatchdog?.cancel()
        // 1.0.2 磁力等待：记下武装时的加载文案，
        // 30 秒到点时文案已推进（片头百分比上涨/
        // 阶段变化）说明有进度，续等不落失败页；
        // 只有文案 30 秒纹丝不动（无进度）才落锤。
        // 日记 #818：片头 50%·14 节点·793KB/s
        // 正在下，被通用 30 秒看门狗杀掉
        let armedMessage = engine.loadingMessage
        loadingWatchdog = Task {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            guard initialResolving || engine.phase == .loading
            else { return }
            if !initialResolving,
               Self.loadingProgressAdvanced(
                   from: armedMessage,
                   to: engine.loadingMessage) {
                DiaryStore.shared.add(
                    "播放页加载看门狗：加载有进度"
                        + "（「\(engine.loadingMessage)」），续等"
                )
                armLoadingWatchdog()
                return
            }
            // 磁力找节点与元数据 120 秒上限对齐
            // （1.0.4，日记 #827）：prepare 阶段
            // 0 节点文案不推进、恢复链未启动，
            // 旧版 30 秒通用看门狗在 120 秒期限
            // 一半就落失败页，慢热种子/DHT 冷
            // 启动被误杀。prepare 未满 130 秒
            // （120 元数据 + 余量）续等，期限到
            // 由协调器自己的元数据超时定性落页；
            // 片头阶段文案带百分比推进判定，
            // 不受本条影响
            if !initialResolving,
               let magnetElapsed =
                   engine.magnetPrepareElapsed,
               magnetElapsed < 130,
               engine.loadingMessage
                   .contains("磁力节点") {
                DiaryStore.shared.add(
                    "播放页加载看门狗：磁力找节点中"
                        + "（已等 \(Int(magnetElapsed)) 秒，"
                        + "元数据上限 120 秒），续等"
                )
                armLoadingWatchdog()
                return
            }
            if !initialResolving,
               engine.recoveryChainActiveWithinBudget {
                DiaryStore.shared.add(
                    "播放页加载看门狗：恢复链进行中，续等"
                )
                armLoadingWatchdog()
                return
            }
            // 本地流不许页级计时落页（#562）：首开
            // 涓流挂死时链账面还没恢复尝试，上面的
            // 预算判据认不出它，旧版 30 秒强制失败
            // 页绕过恢复链/换传输/自动回网页（引擎
            // 兜底同秒还在顺延）。交引擎转成普通加
            // 载失败进恢复链，仍在加载就重武装续
            // 等链的结论；失败页只作链的终局
            if !initialResolving,
               engine.routePageLoadingWatchdogToRecovery() {
                if engine.phase == .loading {
                    armLoadingWatchdog()
                }
                return
            }
            DiaryStore.shared.add(
                "播放页加载看门狗触发：卡在「\(engine.loadingMessage)」"
                    + "已 30 秒，强制落失败页"
            )
            engine.failInitialLoad(
                message: "加载超时（卡在「\(engine.loadingMessage)」），请点重试"
            )
        }
    }

    private func cancelLoadingWatchdog() {
        loadingWatchdog?.cancel()
        loadingWatchdog = nil
    }

    /// 加载进度是否推进：磁力文案比片头百分比
    /// （百分比涨才算推进，速度抖动不算，防永
    /// 不超时）；其余文案变化即阶段推进
    private static func loadingProgressAdvanced(
        from old: String, to new: String
    ) -> Bool {
        if old == new { return false }
        func headPercent(_ text: String) -> Int? {
            guard let range = text.range(of: "片头 "),
                  let end = text[range.upperBound...]
                      .firstIndex(of: "%")
            else { return nil }
            return Int(text[range.upperBound..<end])
        }
        if let oldPercent = headPercent(old),
           let newPercent = headPercent(new) {
            return newPercent > oldPercent
        }
        // 1.0.3：找节点阶段 0 节点不算进度，
        // 文案从「正在连接」变「已连 0 个」
        // 只是阶段变化，日记 #824 误判有进度
        // 续等。节点数上涨才算推进
        func peerCount(_ text: String) -> Int? {
            guard let range = text.range(of: "已连 "),
                  let end = text[range.upperBound...]
                      .firstIndex(of: " ")
            else { return nil }
            return Int(text[range.upperBound..<end])
        }
        if let newPeers = peerCount(new) {
            let oldPeers = peerCount(old) ?? 0
            return newPeers > oldPeers
        }
        if new.contains("正在找磁力节点")
            || new.contains("正在连接磁力节点") {
            return false
        }
        return true
    }

    /// 取址结果（修复轮 31）：超时与取址失败分开报错
    private enum ResolveOutcome {
        case resolved(PlaybackRequest)
        case failed
        case timedOut
    }

    /// 页内取址的硬超时竞速（修复轮 31）：模块内部可
    /// 能自己重试很久（设备注册失败循环等），20 秒没
    /// 结果就先落失败页（可重试），不等它耗完；底层
    /// 调用停不掉的由它去，页面不再陪绑。30 秒看门
    /// 狗继续作引擎加载阶段的兜底
    private func resolveWithTimeout(
        _ resolve: @escaping () async -> PlaybackRequest?
    ) async -> ResolveOutcome {
        // continuation 竞速硬超时：task group 在取消后
        // 仍等不响应取消的底层调用收尾，超时不硬；这里
        // 先到者 resume、迟到者丢弃，页面到点即走
        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var resumed = false
            func claim() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if resumed { return false }
                resumed = true
                return true
            }
        }
        return await withCheckedContinuation { continuation in
            let once = Once()
            Task {
                let outcome: ResolveOutcome
                if let resolved = await resolve() {
                    outcome = .resolved(resolved)
                } else {
                    outcome = .failed
                }
                if once.claim() {
                    continuation.resume(returning: outcome)
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                if once.claim() {
                    continuation.resume(returning: .timedOut)
                }
            }
        }
    }

    /// 轻量补续播（2.2.2 线 A）：判据与回前台恢复的
    /// 续播分支完全相同——引擎已就绪、播放意图还在、
    /// 实际没在播就补一记 play()。只做续播不做重装
    /// （重装仍只走 recoverAfterBackground 本体）；由
    /// 回前台本体、延迟复查、小窗落定事件三路共用，
    /// source 只用于日记区分来路
    private func resumeCheckIfNeeded(source: String) {
        // 被盖页不抢播：不在屏的旧页不许续播出声
        guard isOnScreen else { return }
        if engine.phase == .ready, !engine.isPaused,
           !engine.isPlaying {
            // 表面校验（2.2.16）：旧版续播判据只看引
            // 擎状态、从不问画面在不在屏上——软件内
            // 核 play() 又是乐观置位，表面脱钩时声音
            // 续上了、画面永远不来（诊断 §3.2）。续
            // 播判定通过后、play 之前先验表面：软件
            // 内核未呈上就先重挂再续播。系统内核无
            // 等价的呈上取样/重挂机制（其表面由
            // AVPlayerLayer 与系统小窗恢复链管理），
            // 本项只覆盖软件内核
            if engine.activeKernel == .software,
               !(engine.softwareControl?.kernelIsPresented()
                 ?? false) {
                DiaryStore.shared.add(
                    "\(source)：续播前发现软件画面未上屏"
                        + "（视图状态：\(engine.softwareControl?.kernelViewStateDescription() ?? "无视图")），"
                        + "先重挂表面再续播"
                )
                engine.softwareControl?.kernelRehost()
            }
            // 出声仲裁（2.2.16）：本页引擎出声前先把
            // 其他正在出声的引擎暂停（如推荐流条目
            // 引擎在盖子底下自行续播的残局），保证同
            // 一时刻只有一个引擎出声
            engine.claimAudibleFocus()
            // 恢复接管留痕（2.2.16）：代次推进后，两
            // 桥还挂着的退后台补启登记即告过期，不
            // 会再迟到启动小窗与本次恢复并发
            engine.noteForegroundRecoveryTakeover()
            DiaryStore.shared.add(
                "\(source)：引擎被停住，按播放意图续播"
            )
            PlaybackEngine.activateAudioSession()
            engine.play()
        }
    }

    /// 延迟复查排程（2.2.2 线 A）：回前台时小窗还没
    /// 落定就先挂一个 0.8 秒后的补查——到点时两个
    /// 小窗都已落定且页面仍在前台才执行轻量续播；
    /// 取消口径（2.2.4 线 B 收窄）：只在页面消失或
    /// 被更新一次前台事件排的新复查取代时取消（本
    /// 函数开头先撤旧的），scenePhase 变化本身不再
    /// 无条件取消，防竞态下复查被误撤
    /// 有限重试（2.3.0，症状 2 H2）：旧版复查只有一
    /// 次机会——到点时 scenePhase 不是 .active、或小
    /// 窗还没落定，复查即永久丢失（立即检查见
    /// isPlaying=true 跳过、随后 didStop 暂停，之后
    /// 再无触发点）。守门落空时落三值取证行并最多再
    /// 挂 3 次（共 4 次、约 3.2 秒），仍不通过就放弃
    /// 并留行
    private func scheduleDeferredResumeCheck(attempt: Int = 0, guardRetry: Int = 0) {
        // 非递归入口清进度锚点：新一轮复查不许拿上一
        // 轮的锚点误判未推进（递归调用 attempt/guard
        // Retry 至少一项非零，不清）
        if attempt == 0, guardRetry == 0 {
            foregroundAnchorPosition = nil
        }
        deferredResumeCheck?.cancel()
        deferredResumeCheck = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            // 被盖页不抢播：离屏即放弃本轮复查，不重试
            guard isOnScreen else { return }
            guard scenePhase == .active,
                  !softwarePipBridge.isActive,
                  !pipBridge.isActive else {
                DiaryStore.shared.add(
                    "回前台延迟复查守门落空（第 \(attempt + 1) 次）："
                        + "scenePhase=\(scenePhase) · \(pipGateTrace)"
                )
                if guardRetry < 12 {
                    scheduleDeferredResumeCheck(
                        attempt: attempt, guardRetry: guardRetry + 1)
                } else {
                    DiaryStore.shared.add(
                        "回前台延迟复查：守门重试耗尽，放弃")
                }
                return
            }
            resumeCheckIfNeeded(source: "回前台补续播（延迟复查）")
            reloadFailedEngineIfNeeded(
                source: "回前台补续播（延迟复查）")
            // 前台进度看门狗：isPlaying 乐观置位但实际没推进时
            // （后台缓冲空/表面脱钩），旧判据全部跳过、静默卡死。
            // 0.8 秒记锚点，2.4 秒未推进先重挂+play，3.2 秒仍不动整段重装
            if engine.phase != .ready, !engine.isPaused,
               engine.phase == .loading, guardRetry < 12 {
                scheduleDeferredResumeCheck(
                    attempt: 0, guardRetry: guardRetry + 1)
            } else if engine.phase == .ready, !engine.isPaused {
                if foregroundAnchorPosition == nil {
                    foregroundAnchorPosition = engine.currentTime
                    scheduleDeferredResumeCheck(attempt: 1)
                } else if let anchor = foregroundAnchorPosition,
                          engine.currentTime - anchor < 0.5 {
                    if attempt < 3 {
                        DiaryStore.shared.add("回前台进度未推进，重挂表面并续播")
                        if engine.activeKernel == .software {
                            engine.softwareControl?.kernelRehost()
                        }
                        engine.claimAudibleFocus()
                        PlaybackEngine.activateAudioSession()
                        engine.play()
                        scheduleDeferredResumeCheck(attempt: attempt + 1)
                    } else {
                        DiaryStore.shared.add("回前台进度仍未推进，整段重装续播")
                        foregroundAnchorPosition = nil
                        reloadAtCurrentPosition(
                            source: "回前台进度看门狗")
                    }
                } else {
                    foregroundAnchorPosition = nil
                }
            }
        }
    }

    /// 失败态整段重装（2.3.0，症状 1 H1）：回前台时引
    /// 擎已落 .failed（后台链走满 75 秒终局），只
    /// play() 是空转——按当前位置整段重装，与推荐流
    /// activateIfNeeded 的 .failed 分支同口径（整段重
    /// 新激活）。load() 自带新链预算清零；两次重装至
    /// 少隔 5 秒，防重装又快败、复查几拍内连着重装
    /// 整段重装先重取址（流断/签名过期时旧地址重装
    /// 只会再死一次）：onRefresh 拿到新请求就用新的，
    /// 取不到回落当前请求；位置始终带回离开时进度
    private func reloadAtCurrentPosition(source: String) {
        let position = engine.currentTime
        Task {
            var reload = effectiveRequest(activeRequest)
            // 失败态整段重装同样是恢复重取址（build252）：
            // 失败线路反馈照记，模块清缓存再给新计划
            session?.noteRecoveryFailure(
                engine.currentRequest ?? activeRequest)
            if let session,
               let fresh = await session.onRefresh?(session) {
                currentRequest = fresh
                reload = effectiveRequest(fresh)
            }
            // await 后复核：取址期间页面被盖/用户暂停/
            // 引擎已自行恢复就绪时，不许整段重装抢播
            guard isOnScreen, !engine.isPaused,
                  engine.phase != .ready else { return }
            if position > 5, position > reload.startPosition {
                reload.startPosition = position
            }
            DiaryStore.shared.add(
                "\(source)：整段重装续播"
                    + "（起始位置 \(safeSecondsInt(reload.startPosition)) 秒）"
            )
            engine.claimAudibleFocus()
            PlaybackEngine.activateAudioSession()
            engine.noteForegroundRecoveryTakeover()
            engine.load(reload, autoplay: true)
        }
    }

    private func reloadFailedEngineIfNeeded(source: String) {
        // 暂停态不自动整段重装（日记 310/311）：后台
        // 播放关时切后台暂停、链在后台落失败，回前
        // 台旧版在此整段重装并 autoplay 出声，绕过
        // 暂停意图、也绕过引擎待消费的切后台硬解失
        // 效标记（重装新链硬解再死一轮）。保持失败
        // 态等用户点播，play() 凭标记直接软解重开
        guard engine.phase == .failed, !engine.isPaused else { return }
        if let last = lastFailedReloadAt,
           Date().timeIntervalSince(last) < 5 {
            return
        }
        lastFailedReloadAt = Date()
        reloadAtCurrentPosition(source: "\(source)：引擎处于失败态")
    }

    /// 回前台恢复（修复轮 29）：切后台/熄屏回来播不
    /// 了的修法——引擎已就绪但被系统停住（播放意图
    /// 还在、实际没在播）就续播；引擎被卸空（idle
    /// 且手里有可播请求）就按当前请求重装；还在加
    /// 载的把看门狗重新计时，防后台把计时冻住
    /// 收起浮在播放页上的小窗（回前台/复查共用）：
    /// 本页两桥 + 旧页托管窗一并收，续播交页内
    private func collapsePiPOverPlayer(source: String) {
        if pipBridge.isActiveOrStarting {
            DiaryStore.shared.add(
                "\(source)：播放页在屏，收起小窗页内续播")
            pipBridge.stop()
        }
        if softwarePipBridge.isActiveOrStarting {
            DiaryStore.shared.add(
                "\(source)：播放页在屏，收起小窗页内续播（软件内核）")
            softwarePipBridge.stop()
        }
        PlaybackKeepAlive.shared.stopAdoptedPiPForPlayerReturn(
            excludingSystem: pipBridge,
            excludingSoftware: softwarePipBridge
        )
    }

    private func recoverAfterBackground() {
        // 被盖页不抢播：不在屏的旧页回前台不恢复播放
        guard isOnScreen else { return }
        foregroundAnchorPosition = nil
        // 小窗进行中不碰引擎（2.2.1 线 B）：小窗/灵动
        // 岛回来时引擎正由小窗链路托管，前台恢复的
        // 续播/重装判断只会与小窗打架（2.2.0 真机：
        // 回来卡顿播不了）——任一小窗激活直接跳过；
        // 但跳过不能是终点（2.2.2 线 A）：小窗落定
        // 后没有任何 scenePhase 变化会再触发本函数，
        // 跳过时挂一次延迟复查、落定事件另有补查，
        // 两路都汇到 resumeCheckIfNeeded
        if softwarePipBridge.isActive || pipBridge.isActive {
            DiaryStore.shared.add(
                "播放页回前台：小窗进行中，跳过恢复检查"
                    + "（\(pipGateTrace)）"
            )
            scheduleDeferredResumeCheck()
            return
        }
        // 续播分支已抽为共用函数（2.2.2 线 A）；其判
        // 据与 .idle/.loading 两分支按 phase 互斥，
        // 顺序调用与原 if/else-if 链行为等价
        resumeCheckIfNeeded(source: "播放页回前台")
        if engine.phase == .failed {
            // 失败态整段重装（2.3.0，症状 1 H1）：后台
            // 死链回来无人重装是本轮头号缺口——恢复链
            // 无 .failed 分支，回来只剩失败页。按当前
            // 位置整段重装（与推荐流 .failed 分支同口
            // 径），不要只续播
            reloadFailedEngineIfNeeded(source: "播放页回前台")
        } else if engine.phase == .idle,
                  activeRequest.url != nil
                    || !activeRequest.variants.isEmpty {
            // 真卸空才重装，且必须带回离开时的位置
            // （优化轮 ㉑：旧版从原始请求重装、位置归零）
            var reload = effectiveRequest(activeRequest)
            if engine.currentTime > 5,
               engine.currentTime > reload.startPosition {
                reload.startPosition = engine.currentTime
            }
            DiaryStore.shared.add(
                "播放页回前台：引擎已卸空，重装当前请求续播"
                    + "（起始位置 \(safeSecondsInt(reload.startPosition)) 秒）"
            )
            // 出声仲裁（2.2.16）：重装出声前同样先让
            // 其他正在出声的引擎让位；重装本身经
            // load() 推进装载代次，挂起补启的代次校
            // 验随之过期，不必另记接管代次
            engine.claimAudibleFocus()
            engine.load(reload, autoplay: true)
        } else if engine.phase == .loading || initialResolving {
            armLoadingWatchdog()
        }
        // 无条件延迟复查（2.2.4 线 B）：普通路径也排
        // 一次——瞬时检查只有一次机会，若内核暂停落
        // 地晚于检查（挂起期间排队的主队列回调常如
        // 此），旧版之后再无触发点、永久暂停；0.8 秒
        // 后的复查与瞬时检查共用判据，小窗进行中时
        // 其守卫（两桥须 inactive）会自行落空不误伤
        scheduleDeferredResumeCheck()
    }

    /// 弹幕加载（build262）：本源声明弹幕能力先取
    /// 本源；无能力/为空走自动适配（剧名+集号
    /// match→comment，匹配不准不显示）。全程
    /// 日记留痕，服务未通如实记不崩
    private func loadDanmaku() {
        danmakuController.reset()
        danmakuDelayTask?.cancel()
        danmakuDelayTask = nil
        guard let session else { return }
        // build263：弹幕关不拉取（旧版本源仍整集拉）
        guard danmakuPreferences.enabled else { return }
        let index = session.index
        let label = session.episodeLabels.indices
            .contains(index)
            ? session.episodeLabels[index] : ""
        let episode = Int(label) ?? index + 1
        let expected = (currentRequest ?? request)
            .expectedDuration
        let title = session.displayTitle
        // build263 降载：真加载延迟到首帧就绪且
        // 缓冲领先≥3 秒、或起播后 2 秒（先到为准），
        // 不与起播/切集装载重叠抢主线程与带宽；
        // 切集/关弹幕取消旧任务
        danmakuDelayTask = Task { @MainActor in
            let startedAt = Date()
            while !Task.isCancelled {
                let elapsed = Date()
                    .timeIntervalSince(startedAt)
                let bufferedEnough = engine.phase == .ready
                    && engine.bufferedLeadSeconds >= 3
                if bufferedEnough || elapsed >= 2 { break }
                try? await Task.sleep(
                    nanoseconds: 200_000_000)
            }
            guard !Task.isCancelled,
                  session.index == index,
                  danmakuPreferences.enabled else { return }
            danmakuController.load(
                provider: session.danmakuProvider,
                task: session.danmakuTask(for: index),
                preferences: danmakuPreferences,
                auto: DanmakuController.AutoContext(
                    title: title,
                    episode: episode,
                    localDuration: engine.duration > 60
                        ? engine.duration : expected)
            )
        }
    }

    /// 跳过片头：起始位置不足片头秒数时抬到片头结束处
    private func effectiveRequest(_ base: PlaybackRequest) -> PlaybackRequest {
        var result = base
        // 默认画质（改动15）：起播/切集优先选设置
        // 档——有该档用该档，无则不高于它的最高档，
        // 都没有用最低档；自动（0）、单档、本地文件、
        // 已手动切过画质时不动（手动选择不被覆盖）
        let targetQuality = settings.defaultQuality
        if targetQuality > 0, !qualityManuallyChosen,
           !result.isLocal, result.variants.count > 1 {
            // 按归一标准档选（build255 网飞猫）：
            // 线路 quality 是 q-v 编码（1080/1079
            // 同为 1080 档），旧版按编码值比，
            // 默认 720/480 时选到编码最小的末位
            // 线（IK）顶掉极速蓝光。同档多线认源
            // 序首条（健康排行顺序），不重排
            let playable = result.variants.filter(\.isPlayable)
            let belowTier = playable.filter {
                $0.displayQuality > 0
                    && $0.displayQuality < targetQuality
            }.map(\.displayQuality).max()
            let aboveTier = playable.filter {
                $0.displayQuality > 0
            }.map(\.displayQuality).min()
            // 当前线已是目标档就不切（卡顿已切到
            // 超清2 时不因默认档把极速蓝光选回）
            let chosen = playable.first {
                $0.url == result.url
                    && $0.displayQuality == targetQuality
            } ?? playable.first {
                $0.displayQuality == targetQuality
            } ?? belowTier.flatMap { tier in
                playable.first { $0.displayQuality == tier }
            } ?? aboveTier.flatMap { tier in
                playable.first { $0.displayQuality == tier }
            }
            if let chosen,
               chosen.quality != result.quality
                   || chosen.url != result.url {
                result = result.withVariant(chosen)
            }
        }
        let intro = Double(settings.skipIntroSeconds)
        if intro > 0, result.startPosition < intro {
            result.startPosition = intro
        }
        return result
    }

    private func wireEngine() {
        if let session {
            engine.onProgress = { position, duration in
                session.onProgress?(session, position, duration)
            }
            engine.onPaused = { position, duration in
                if let immediate = session.onImmediateProgress {
                    immediate(session, position, duration)
                } else {
                    session.onProgress?(session, position, duration)
                }
            }
        }
        engine.onEnded = {
            // 播完立即推终局进度（159）
            saveProgressNow()
            if sleepOption == .episodeEnd {
                engine.pause()
                return
            }
            guard settings.autoAdvance else { return }
            Task { await autoAdvanceToNext() }
        }
        engine.onOutroReached = {
            if sleepOption == .episodeEnd {
                engine.pause()
                return
            }
            guard settings.autoAdvance else { return }
            Task { await autoAdvanceToNext() }
        }
        engine.onRecover = { [self] reason, attempt in
            await recoverRequest(reason: reason, attempt: attempt)
        }
    }

    /// 恢复取址：同画质备用线路（backupUrls）已由
    /// 引擎恢复链统一先行切换（推荐流/详情页共用，
    /// 每条只试一次、不同主机优先），本函数只在
    /// 备用切完后被问到——前 3 次重新取地址，之后
    /// 换一个画质变体的地址，再不行继续取址。换
    /// 变体排除同主机与 403 记忆主机：同主机全档
    /// 403 时换档只是空转（日记 #222），无异主机
    /// 变体就直接重新取址
    private func recoverRequest(reason: String, attempt: Int) async -> PlaybackRequest? {
        guard let session else { return nil }
        // 以引擎当前请求为准：引擎切过备用线路时
        // 本页 currentRequest 还是旧主地址
        let current = engine.currentRequest ?? activeRequest
        if attempt > 3 {
            // 先记失败反馈（build255）：本地换变体
            // 也算这条线失败，入队待报源健康账、
            // 入本会话失败集防反复选；旧版只在
            // 重取址路径记，本地换线失败的坏线
            // 源学不到、下一轮还可能被选回
            session.noteRecoveryFailure(current)
            let currentHost = current.url?.host ?? ""
            // 线路编码源（网飞猫 siteId）：按
            // variants 源序（健康排行）取下一条
            // 未失败线，同主机下一线不跳过
            // （超清2 与极速蓝光同流异节点）；
            // 普通源维持异主机优先原口径
            let lineCoded = current.variants.contains {
                !$0.siteId.isEmpty
            }
            if let alternative = current.variants.first(where: {
                $0.quality != current.quality && $0.isPlayable
                    && $0.url != current.url
                    && (lineCoded
                        || ($0.url?.host ?? "") != currentHost)
                    && ($0.siteId.isEmpty
                        || !session.failedSiteIdsThisSession
                            .contains($0.siteId))
                    && !Host403MemoryStore.isBlocked(
                        host: $0.url?.host
                    )
            }) {
                let switched = current.withVariant(alternative)
                currentRequest = switched
                return switched
            }
        }
        // 播放反馈契约（build252）：重取址前把当前
        // 失败变体的线路 id/名记进会话，取址闭包
        // 消费后经 task.failedSiteId/
        // failedLineName + forceRefresh/
        // playbackFailed 传给模块
        session.noteRecoveryFailure(current)
        let fresh = await session.onRefresh?(session)
        if let fresh {
            currentRequest = fresh
        }
        return fresh
    }

    private func saveProgressNow() {
        guard let session else { return }
        // 零进度也落（播放开始建记录，159）
        if let immediate = session.onImmediateProgress {
            immediate(session, engine.currentTime, engine.duration)
        } else {
            session.onProgress?(
                session, engine.currentTime, engine.duration)
        }
    }

    // MARK: 切集 / 选集 / 清晰度

    /// 切集封面卡的带入方式（修复轮 25）
    private enum EpisodeCoverStyle {
        /// 按钮切集：程序化滑入封面卡再切
        case animate
        /// 手势切集：卡已由拖动带入并定格
        case alreadyUp
        /// 自动连播：不带卡，集尾自然衔接
        case none
    }

    /// 上一集末帧抓取（优化轮 ⑰）：只走软件内核的
    /// kernelSnapshot（读当前解码帧、不落盘）；系统
    /// 内核没有对应的无副作用取帧口子（captureScreenshot
    /// 会写文件），回落封面卡
    private func captureLastFrameImage() async -> UIImage? {
        guard engine.activeKernel == .software,
              let cgImage = await engine.softwareControl?
                .kernelSnapshot()
        else { return nil }
        return UIImage(cgImage: cgImage)
    }

    /// 自动连播入口（播完/片尾共用）：先置在途标记
    /// 压住暂停大钮闪现，片尾与播完双触发只认第一
    /// 次；标记在切集返回后清（新集装载已发出、引擎
    /// 不再是上一集 paused 态，失败则恢复正常显示）
    private func autoAdvanceToNext() async {
        guard !autoAdvancing else { return }
        autoAdvancing = true
        defer { autoAdvancing = false }
        await switchEpisode(
            previous: false, coverStyle: .none, auto: true
        )
    }

    private func switchEpisode(
        previous: Bool, coverStyle: EpisodeCoverStyle = .animate,
        auto: Bool = false
    ) async {
        guard let session else { return }
        // 切换中重复触发不静默丢弃（自动连播除外，
        // 那是程序路径不打扰用户）
        guard !switching else {
            if !auto { showToast("正在切换，请稍候") }
            return
        }
        // 已到最后一集/第一集（2.2.12）：onNext/onPrevious
        // 取不到时旧行为弹「下一集加载失败」——播完不是
        // 失败。canNext/canPrevious 由会话按集数表维护，
        // 播完前即已是最终态，直接按它分流，不走取址；
        // 取址失败（canNext 为真但 onNext 回空）仍走旧路
        if !previous, !session.canNext {
            // 自动连播到最后一集不弹失败式提示
            if !auto { showToast("已经是最后一集") }
            return
        }
        if previous, !session.canPrevious {
            showToast("已经是第一集")
            return
        }
        // 截流会话无原生 handler（181）：上下集/
        // 自动连播回网页以目标集重新截流，不摆
        // 点了没反应的钮
        if (previous ? session.onPrevious : session.onNext) == nil,
           let webFallback = session.onEpisodeWebFallback {
            saveProgressNow()
            webFallback(session, session.index + (previous ? -1 : 1))
            dismiss()
            return
        }
        switching = true
        // 218：切集/选集先取消在途预取，旧任务醒来不再
        // 给旧目标预开影子（见 prefetchNeighborEpisodes）
        prefetchTask?.cancel()
        prefetchTask = nil
        defer { switching = false }
        saveProgressNow()
        session.lastError = nil
        session.lastLockedEpisode = nil
        // 切集前快照（181）：handler 先推进 index
        // 再取址，取址失败旧版集号不回滚——历史/
        // 选集高亮/上下集可用性全错位到没播成的集
        let snapshot = (index: session.index,
                        canNext: session.canNext,
                        canPrevious: session.canPrevious)
        if coverStyle != .none {
            // 切集瞬间先抓末帧（优化轮 ⑰）：必须赶在
            // onNext/onPrevious 触发新集加载之前——加载
            // 一开始旧帧就没了
            episodeCardSnapshot = await captureLastFrameImage()
        }
        if coverStyle == .animate {
            await raiseEpisodeCard(previous: previous)
        }
        let next = previous
            ? await session.onPrevious?(session)
            : await session.onNext?(session)
        if next == nil {
            session.index = snapshot.index
            session.canNext = snapshot.canNext
            session.canPrevious = snapshot.canPrevious
        }
        await applySwitched(
            next,
            fallbackMessage: previous ? "上一集加载失败" : "下一集加载失败",
            revealControls: !auto
        )
    }

    /// 按钮切集的封面卡带入（修复轮 25）：目标集封
    /// 面卡从屏幕边缘滑入、整页滑过（0.28 秒）后定
    /// 格——与手势路径的松手动画共用同一套状态
    private func raiseEpisodeCard(previous: Bool) async {
        guard episodeCard == nil, let session else { return }
        let target = previous ? session.index - 1 : session.index + 1
        guard session.episodeLabels.indices.contains(target)
        else { return }
        episodeCardGeneration += 1
        episodeCard = EpisodeSwitchCard(
            targetIndex: target,
            label: session.episodeLabels[target],
            isNext: !previous,
            baseOffset: previous ? -slideSpan : slideSpan
        )
        episodeCardSettled = false
        episodeCardOpacity = 1
        // 位移动效统一走面板基线（优化轮 ㉒）
        withAnimation(PlayerPage.panelAnim) {
            episodeSlideOffset = previous ? slideSpan : -slideSpan
        }
        try? await Task.sleep(nanoseconds: 330_000_000)
        settleEpisodeCard()
    }

    /// 封面卡定格（修复轮 25）：卡的基准位移与画面
    /// 偏移做快照互换（卡归 0、画面归 0）——互换在
    /// 卡的全屏遮盖下完成，用户看不到画面归位；此
    /// 后卡停留展示集号与加载转圈，直到新集首帧就
    /// 绪由 dismissEpisodeCard 淡出交接
    private func settleEpisodeCard() {
        guard var card = episodeCard else { return }
        card.baseOffset = 0
        episodeCard = card
        episodeSlideOffset = 0
        episodeCardSettled = true
    }

    /// 封面卡淡出（修复轮 25）：新集首帧已就绪时调
    /// 用；未定格的卡（异常路径）直接清
    private func dismissEpisodeCard() {
        guard episodeCard != nil else { return }
        guard episodeCardSettled else {
            clearEpisodeCard()
            return
        }
        episodeCardGeneration += 1
        let generation = episodeCardGeneration
        withAnimation(PlayerPage.controlsAnim) {
            episodeCardOpacity = 0
        }
        Task {
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard generation == episodeCardGeneration else { return }
            episodeCard = nil
            episodeCardSettled = false
            episodeCardOpacity = 1
            episodeSlideOffset = 0
            episodeCardSnapshot = nil
        }
    }

    /// 封面卡立即清除（失败/打断路径，修复轮 25）
    private func clearEpisodeCard() {
        episodeCardGeneration += 1
        cardFrameWaitGeneration += 1
        episodeCard = nil
        episodeCardSettled = false
        episodeCardOpacity = 1
        episodeSlideOffset = 0
        episodeCardSnapshot = nil
    }

    /// 切集卡交接判定（优化轮 ⑰）：软件内核的
    /// phase == .ready 只代表内核自报就绪（其位置是
    /// 墙钟推算），帧可能还没上屏——旧版一 ready 就
    /// 撤卡，撤完只剩黑屏/定格配转圈（用户截图实
    /// 证：时长已拿到、帧没上）。改绑首帧证据：软
    /// 件内核等 kernelHasRenderedFrame() 为真才撤
    /// 卡；150ms 轮询、上限 4 秒兜底撤卡（帧证据异
    /// 常时不把用户永困在卡上，之后由引擎的未上屏
    /// 自愈/看门狗接手）。系统内核的 ready 由条目
    /// 状态驱动、帧随至，沿用即撤
    private func dismissCardOnFirstFrame() {
        guard episodeCard != nil else { return }
        guard engine.activeKernel == .software,
              let control = engine.softwareControl else {
            dismissEpisodeCard()
            return
        }
        if control.kernelHasRenderedFrame() {
            dismissEpisodeCard()
            return
        }
        cardFrameWaitGeneration += 1
        let generation = cardFrameWaitGeneration
        Task {
            for _ in 0..<26 {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard generation == cardFrameWaitGeneration,
                      episodeCard != nil else { return }
                if control.kernelHasRenderedFrame() { break }
            }
            guard generation == cardFrameWaitGeneration
            else { return }
            DiaryStore.shared.add(
                "切集卡交接：首帧证据等待结束"
                    + "（已渲染=\(control.kernelHasRenderedFrame())）"
            )
            dismissEpisodeCard()
        }
    }

    /// 手势切集松手提交（修复轮 25）：卡方向与目标
    /// 一致时整页滑过（0.3 秒）后定格、再走正式切
    /// 集；不一致（拖动中途反向过头）丢卡走普通切集
    private func commitEpisodeSwipe(previous: Bool) {
        guard let card = episodeCard, card.isNext == !previous
        else {
            clearEpisodeCard()
            Task {
                await switchEpisode(previous: previous, coverStyle: .none)
            }
            return
        }
        episodeCardGeneration += 1
        withAnimation(PlayerPage.panelAnim) {
            episodeSlideOffset = card.isNext ? -slideSpan : slideSpan
        }
        Task {
            try? await Task.sleep(nanoseconds: 330_000_000)
            settleEpisodeCard()
            await switchEpisode(previous: previous, coverStyle: .alreadyUp)
        }
    }

    /// 手势切集未达阈值（修复轮 25）：画面与跟入的
    /// 卡一起弹回原位，随后清卡
    private func cancelEpisodeSwipe() {
        guard episodeCard != nil else {
            episodeSlideOffset = 0
            return
        }
        episodeCardGeneration += 1
        let generation = episodeCardGeneration
        withAnimation(PlayerPage.panelAnim) {
            episodeSlideOffset = 0
        }
        Task {
            try? await Task.sleep(nanoseconds: 330_000_000)
            guard generation == episodeCardGeneration,
                  !episodeCardSettled else { return }
            episodeCard = nil
            episodeCardSnapshot = nil
        }
    }

    /// 相邻集预解析（修复轮 25）：当前集就绪后把下
    /// 一集（优先）与上一集的地址提前解析进会话缓
    /// 存——切集时 handler 命中缓存、跳过模块取址，
    /// 只剩引擎起播（治播放页切集卡）。顺序执行不
    /// 与播放抢带宽；无预解析注入的会话（本地文件
    /// 等）直接跳过
    private func prefetchNeighborEpisodes() {
        guard let session,
              let onPrefetch = session.onPrefetchEpisode
        else { return }
        let index = session.index
        let canNext = session.canNext
        let canPrevious = session.canPrevious
        // 218 切集闪退竞态：预取可取消且带集号守门——
        // 旧版裸 Task 无取消无守门，快速切集后旧任务
        // 醒来会给正在播的集/已切走的集再预开影子，
        // 多份解码叠加。每步回来都验「还是这一集」
        prefetchTask?.cancel()
        prefetchTask = Task {
            if canNext {
                await onPrefetch(session, index + 1)
                guard !Task.isCancelled,
                      session.index == index else { return }
                // 下一集预热（2.2.1 线 B）：取址缓存命
                // 中才做——变体门控提前跑完、代理头部
                // 提前缓冲，切集时这两段不再现等；未
                // 命中（取址失败/无缓存）直接跳过。只
                // 预热下一集，上一集不做
                if let nextRequest = session.cachedEpisode(index + 1) {
                    // build263 预加载闸：当前缓冲领先
                    // <8 秒或 stalled 时不启动整集预下/
                    // 影子解码与当前播放抢带宽 CPU，
                    // 等缓冲恢复（最多等 30 秒，超时
                    // 本轮放弃预开、切集走原路；缓冲已
                    // 到片尾不算不足）。整集预下另有
                    // LocalFileServer 闸兜底排队
                    let waitStartedAt = Date()
                    while !Task.isCancelled,
                          session.index == index {
                        let bufferedToEnd = engine.duration > 0
                            && engine.bufferedPosition
                                >= engine.duration - 0.5
                        let healthy = !engine.isStalled
                            && (bufferedToEnd
                                || engine.bufferedLeadSeconds >= 8)
                        if healthy { break }
                        if Date().timeIntervalSince(
                            waitStartedAt) >= 30 {
                            DiaryStore.shared.add(
                                "下一集预开跳过：当前缓冲"
                                    + "领先不足 8 秒已等 30 秒，"
                                    + "不与当前播放抢带宽")
                            return
                        }
                        try? await Task.sleep(
                            nanoseconds: 500_000_000)
                    }
                    guard !Task.isCancelled,
                          session.index == index else { return }
                    PlaybackEngine.warmVariantGate(for: nextRequest)
                    LocalFileServer.shared.warmProxyFull(for: nextRequest)
                    // 下一集影子预开（2.2.6 线 2）：在
                    // 门控缓存与整集预下之上再进一步——
                    // 播放器本体提前开到首帧冻住，切集
                    // 命中时直接接管；未就绪/未命中时切
                    // 集走原路，不许更慢
                    engine.prepareNextEpisodeShadow(
                        request: nextRequest,
                        episodeNumber: index + 2
                    )
                }
            }
            guard !Task.isCancelled,
                  session.index == index else { return }
            // 485学官方:不预取上一集,只下一集
        }
    }

    private func selectEpisode(_ index: Int) async {
        guard let session else { return }
        // 切换中/点当前集不静默丢弃，给明确反馈
        guard !switching else {
            showToast("正在切换，请稍候")
            return
        }
        guard index != session.index else {
            showToast("已经是这一集")
            return
        }
        // 截流会话选集回网页（181）：同 switchEpisode
        if session.onSelectEpisode == nil,
           let webFallback = session.onEpisodeWebFallback {
            saveProgressNow()
            webFallback(session, index)
            dismiss()
            return
        }
        switching = true
        // 218：切集/选集先取消在途预取，旧任务醒来不再
        // 给旧目标预开影子（见 prefetchNeighborEpisodes）
        prefetchTask?.cancel()
        prefetchTask = nil
        defer { switching = false }
        saveProgressNow()
        session.lastError = nil
        session.lastLockedEpisode = nil
        // 取址期间升封面卡作加载态（与按钮切集同口
        // 径）：旧版选集后画面毫无变化干等取址，像
        // 没点上。卡定格直升（无滑入动画），新集首
        // 帧就绪由 dismissCardOnFirstFrame 淡出、取
        // 址失败 applySwitched 清卡 + toast
        episodeCardSnapshot = await captureLastFrameImage()
        if episodeCard == nil {
            episodeCardGeneration += 1
            let label = session.episodeLabels.indices
                .contains(index)
                ? session.episodeLabels[index]
                : "第 \(index + 1) 集"
            episodeCard = EpisodeSwitchCard(
                targetIndex: index,
                label: label,
                isNext: index > session.index,
                baseOffset: 0
            )
            episodeSlideOffset = 0
            episodeCardOpacity = 1
            episodeCardSettled = true
        }
        // 选集前快照（181）：取址失败回滚集号，
        // 理由同 switchEpisode
        let snapshot = (index: session.index,
                        canNext: session.canNext,
                        canPrevious: session.canPrevious)
        let target = await session.onSelectEpisode?(session, index)
        if target == nil {
            session.index = snapshot.index
            session.canNext = snapshot.canNext
            session.canPrevious = snapshot.canPrevious
        }
        await applySwitched(target, fallbackMessage: "这一集加载失败")
    }

    private func applySwitched(
        _ next: PlaybackRequest?, fallbackMessage: String,
        revealControls: Bool = true
    ) async {
        guard let next else {
            // 切集没成（修复轮 25）：封面卡立即撤下，
            // 别把用户留在卡上干等
            clearEpisodeCard()
            if let error = session?.lastError {
                showToast(error)
            } else {
                showToast(fallbackMessage)
            }
            return
        }
        currentRequest = next
        // 切集复位手动画质标记：新集重新按默认画质
        qualityManuallyChosen = false
        switchLoadActive = true
        // 旧集的拖动/滑动提示残留清掉：scrubValue 与
        // dragSeekTarget 会把新集进度条与时间钉在旧集
        // 位置（displayPosition 优先取它们），episodeHint
        // 会在新集画面上残留「松手播放下一集」
        scrubReleaseWork?.cancel()
        scrubValue = nil
        isScrubbingProgress = false
        dragSeekTarget = nil
        episodeHint = nil
        // build263 切集取消旧整集预下目标：只保留
        // 新下一集的预下，旧目标（多半是刚切到的
        // 这一集）整下与切集起播同抢带宽
        var keepWarmURLs = Set<String>()
        if let session,
           let nextCached = session.cachedEpisode(
               session.index + 1),
           let url = nextCached.url?.absoluteString {
            keepWarmURLs.insert(url)
        }
        LocalFileServer.shared.cancelFullWarms(
            keepingURLs: keepWarmURLs, reason: "播放页切集")
        // build263：切集按 startMuted 复位静音出口
        // （旧版不复位，影子/上一集静音污染带到
        // 新集整段无声；软件层经 setMuted 同步）
        engine.setMuted(settings.startMuted)
        engine.load(effectiveRequest(next), autoplay: true, isSwitch: true)
        DiaryStore.shared.add(
            "切集声音：startMuted=\(settings.startMuted) "
                + engine.mutedStateDescription)
        // 切集新集开始建记录+立即推（159；旧集已在
        // 切集前 saveProgressNow 立即推）
        if let session {
            let startPos = effectiveRequest(next).startPosition
            if let immediate = session.onImmediateProgress {
                immediate(session, startPos, 0)
            } else {
                session.onProgress?(session, startPos, 0)
            }
        }
        loadDanmaku()
        // 自动连播不弹出控件：用户正沉浸观看、控件已
        // 隐藏时，旧版每切一集整套 chrome 弹出来停
        // 5 秒；手动切集/选集照旧显形确认
        if revealControls {
            showControls()
        }
    }

    /// 本集共用源画质是否已查过（集号对版才算）
    private var sharedVariantsReady: Bool {
        sharedVariantsEpisode == (session?.index ?? -1)
    }

    /// 打开清晰度/播放设置时查共用源画质：只查
    /// 勾选共用源（注入方把关），串行不扇出；
    /// 本集查过不重查，失败/没有整组不显示
    private func loadSharedVariantsIfNeeded() {
        guard let session,
              let fetch = session.sharedQualityVariants,
              !sharedVariantsReady,
              !sharedVariantsLoading else { return }
        let episode = session.index
        sharedVariantsLoading = true
        sharedVariantsTask?.cancel()
        sharedVariantsTask = Task { @MainActor in
            let variants = await fetch(session)
            guard !Task.isCancelled else { return }
            sharedVariantsLoading = false
            // 查的过程中切了集：结果作废，下次打开重查
            guard session.index == episode else { return }
            sharedVariants = variants
            sharedVariantsEpisode = episode
            if !variants.isEmpty {
                DiaryStore.shared.add(
                    "共用源画质：本集多出 "
                        + "\(variants.count) 档可选")
            }
        }
    }

    /// 清晰度选项全集：本源在前、共用源在后，
    /// 按源分组展示（源名大字第一行、画质一行
    /// 三个，见 qualityOptionGroups）。只含共用
    /// 勾选源：注入方只查勾选集、当前源不在勾
    /// 选集时不查其他源；没这部剧/没这一集/取
    /// 不到流的源注入方整组不返回，这里也不生
    /// 成空组占位。选中标记全集只标一个实际
    /// 当前项（同址多档/跨源同址不假标）
    private func allQualityOptions(
        for request: PlaybackRequest
    ) -> [QualityDisplayOption] {
        let base = qualityDisplayOptions(
            for: request, actualTier: actualQualityTier)
        let ownName = session?.sourceName ?? ""
        guard sharedVariantsReady,
              !sharedVariants.isEmpty else {
            // 无共用结果也出源名大字行：变体没带
            // 源名时用会话源名补齐（聚合合成档等）
            let named = ownName.isEmpty ? base : base.map {
                option in
                option.sourceName.isEmpty
                    ? QualityDisplayOption(
                        variant: option.variant,
                        title: "\(ownName) · \(option.shortTitle)",
                        shortTitle: option.shortTitle,
                        sourceName: ownName,
                        isCurrent: option.isCurrent,
                        id: option.id)
                    : option
            }
            return qualityOptionsMarkingSingleCurrent(
                named, requestSourceId: request.sourceId)
        }
        let own = base.map { option in
            let sourceName = ownName.isEmpty
                ? option.sourceName : ownName
            return QualityDisplayOption(
                variant: option.variant,
                title: sourceName.isEmpty
                    ? option.shortTitle
                    : "\(sourceName) · \(option.shortTitle)",
                shortTitle: option.shortTitle,
                sourceName: sourceName,
                isCurrent: option.isCurrent
                    && (option.variant.sourceId.isEmpty
                        || option.variant.sourceId
                            == request.sourceId),
                id: "own#" + option.id)
        }
        // 共用源按源分组（注入方已串行查好、只含
        // 有这部剧且取到流的源），组内画质降序，
        // 线路编码源保持源给的健康序；聚合源的
        // 备用线路展开成可选线路（同本源口径）
        var groups: [(id: String, name: String,
                      variants: [PlaybackVariant])] = []
        for variant in sharedVariants {
            if let i = groups.firstIndex(
                where: { $0.id == variant.sourceId }) {
                groups[i].variants.append(variant)
            } else {
                groups.append((variant.sourceId,
                               variant.sourceName,
                               [variant]))
            }
        }
        var extra: [QualityDisplayOption] = []
        for group in groups where !group.variants.isEmpty {
            let expanded = expandedAggregateLineVariants(
                group.variants)
            let lineCoded = expanded.contains {
                !$0.siteId.isEmpty
            }
            let sorted = lineCoded
                ? expanded
                : expanded.sorted {
                    $0.quality > $1.quality
                }
            for (index, variant) in sorted.enumerated() {
                // 1.0.2 老板定：选项默认只显示画质
                // （如 1080P），不显示线路名/线路N
                let shortTitle = variant.quality > 0
                    ? "\(variant.displayQuality)P" : "默认"
                let isCurrent =
                    variant.sourceId == request.sourceId
                    && variant.url == request.url
                    && variant.playlistText
                        == request.playlistText
                    && variant.url != nil
                let rawKey = variant.url?.absoluteString
                    ?? variant.playlistText ?? ""
                extra.append(makeQualityDisplayOption(
                    variant: variant,
                    shortTitle: shortTitle,
                    sourceName: group.name,
                    isCurrent: isCurrent,
                    actualTier: actualQualityTier,
                    id: "shared#\(group.id)#\(rawKey)#\(index)"))
            }
        }
        return qualityOptionsMarkingSingleCurrent(
            own + extra,
            requestSourceId: request.sourceId)
    }

    private func switchQuality(_ variant: PlaybackVariant) {
        let current = qualityRequest
        // 判重改按变体本体（优化轮 ⑳）：同画质多线
        // 路只比 quality 会把换线路误判成「已是当
        // 前」直接跳过；url / 列表文本任一不同即真
        // 切换。本体同址同源即已是当前线，哪怕
        // 声明档不同（聚合展开副本 quality 归 0）
        // 也不许把同一条流重装一遍
        let sameStream = variant.url == current.url
            && variant.playlistText == current.playlistText
            && (variant.sourceId.isEmpty
                || variant.sourceId == current.sourceId)
            && variant.url != nil
        guard !sameStream else { return }
        guard variant.quality != current.quality
            || variant.url != current.url
            || variant.playlistText != current.playlistText
            || (!variant.sourceId.isEmpty
                && variant.sourceId != current.sourceId)
        else { return }
        var switched = current.withVariant(variant)
        qualityManuallyChosen = true
        switched.startPosition = engine.currentTime
        currentRequest = switched
        // 保留暂停态：旧版恒 autoplay，用户暂停中换
        // 画质会被强行播起来。意图在播（含缓冲）才
        // 自动播，暂停中换完停在原位置等用户点播
        engine.load(switched, autoplay: !engine.isPaused)
        let title = allQualityOptions(for: current)
            .first {
                $0.variant.quality == variant.quality
                    && $0.variant.url == variant.url
                    && $0.variant.playlistText
                        == variant.playlistText
            }?.title ?? variant.label
        // 成功才 toast（181）：先挂待确认，引擎
        // ready 且实际请求为所选变体时由
        // confirmPendingQualityToast 报；失败落
        // 失败页不报假成功
        pendingQualityToast = (
            title: title, quality: variant.quality,
            url: variant.url,
            playlistText: variant.playlistText)
        showToast("正在切换到 \(title)…")
    }

    /// 切画质成功确认（181）：引擎 ready 且实际
    /// 请求与所选变体一致才报「已切换」；被门控
    /// 改选到别的变体时如实报实际画质
    private func confirmPendingQualityToast() {
        guard let pending = pendingQualityToast else { return }
        pendingQualityToast = nil
        let actual = engine.currentRequest
        if actual?.quality == pending.quality,
           actual?.url == pending.url,
           actual?.playlistText == pending.playlistText {
            showToast("已切换到 \(pending.title)")
        } else if let actual, actual.quality > 0 {
            showToast(
                "已切换到 \(actual.currentQualityLabel)")
        }
    }

    // MARK: 控件显隐 / 提示

    @State private var hideWork: DispatchWorkItem?
    /// 自动隐藏宽限（隐藏瞬间点按钮只唤出不执行）：
    /// 自动隐藏后 chrome 以透明态多挂 0.4 秒且仍吃
    /// 点按——手指正朝按钮落下时控件恰好藏掉，这
    /// 一下直接命中按钮执行（同时经 chrome 点按/
    /// 手势层唤回控件），而不是只唤出、要再点一次。
    /// 用户明确点按隐藏不给宽限（hideControls 清旗）
    @State private var controlsGraceActive = false
    @State private var controlsGraceWork: DispatchWorkItem?
    /// 转屏尺寸落定计时（修复轮 25）：见 body 尺寸
    /// 观察处的去抖说明
    @State private var sizeSettleWork: DispatchWorkItem?
    /// 转屏表面重建代次（build272）：自动转横屏
    /// 白屏——尺寸落定后强制重建播放表面重挂
    /// 视频层，不复用旋转中脱钩的旧表面
    @State private var rotationSurfaceEpoch = 0
    @State private var hintWork: DispatchWorkItem?
    @State private var toastWork: DispatchWorkItem?
    /// 最后一次控件层交互时刻（修复轮 15）：隐藏的统一
    /// 判据是「距此刻 ≥ 5 秒」，不再靠各路回调重排计时
    @State private var lastControlsInteraction = Date()
    /// 控件最近一次被唤出的时刻（修复轮 16）：隐藏计时
    /// 的唯一可信起点——hideWork 到点时先查它，距唤出
    /// 不足 5 秒绝不隐藏，与 lastControlsInteraction
    /// （会被引擎 isPlaying 翻转等非用户路径改写）分开，
    /// 保证「点出来至少停满 5 秒」
    @State private var controlsShownAt = Date.distantPast
    /// 隐藏计时代次：每次重排 +1，迟到的旧计时凭代次
    /// 作废，根除 cancel 漏网的孤儿计时提前隐藏
    @State private var hideGeneration = 0
    /// 有 Menu 展开中（修复轮 15）：旧守门不看 Menu，
    /// 菜单展开超过 5 秒照样整层拆除、菜单随宿主消失
    /// （真机「控件一闪而过、菜单点不到」的主因）
    @State private var controlsMenuOpen = false
    @State private var menuFlagWork: DispatchWorkItem?
    /// 点按序列记账（修复轮 16 立、修复轮 17 改）：单击
    /// 即时 toggle；双击的显隐恢复改由识别器确认后在
    /// handleDoubleTap 开头执行。轮 16 曾在单击回调里
    /// 凭 0.4 秒时间窗猜「双击第二拍」并恢复序列开始
    /// 前的快照——唤出控件后 0.4 秒内的跟随点按（去点
    /// 返回/小窗、没精确落在按钮上）被误判成第二拍，
    /// 控件瞬间被恢复成隐藏、且这条路径绕过全部隐藏
    /// 守门（2.0.0 真机「一闪而过」定案，见
    /// pip-controls-diagnosis-2.0.0.md §3.2），轮 17
    /// 删除该机制：单击不再做任何序列猜测
    /// 最近一次双击处理时刻：双击先行处理时，其第二拍
    /// 的单击回调（与双击同为 simultaneous，顺序不定）
    /// 凭它跳过 toggle
    @State private var lastDoubleTapAt: Date?
    /// 双击第一拍的单击 toggle 前的控件显隐：识别器
    /// 确认双击后，handleDoubleTap 开头凭它撤销第一拍
    /// 的 toggle（修复轮 17）
    @State private var controlsVisibleBeforeDoubleTap = true

    private func noteControlsInteraction() {
        lastControlsInteraction = Date()
    }

    private func showControls() {
        // 显形即结束自动隐藏宽限，chrome 回到正常挂载
        controlsGraceActive = false
        controlsGraceWork?.cancel()
        // 显隐统一走动效基线（优化轮 ㉒）：旧版直接
        // 置位、chrome 硬切出现
        withAnimation(PlayerPage.controlsAnim) {
            controlsVisible = true
        }
        // 唤出时刻是隐藏计时的可信起点（修复轮 16）
        controlsShownAt = Date()
        // 不清 controlsMenuOpen：点开二级面板时 chrome 的
        // simultaneous 点按与开面板动作同时触发，清掉标志
        // 会让自动隐藏在面板开着时拆掉控件层（点不到主因）
        noteControlsInteraction()
        scheduleControlsHide()
    }

    /// 隐藏控件的统一出口（修复轮 17）：最小驻留守门
    /// ——距最近一次 showControls 不足 1 秒的隐藏一律
    /// 忽略（只记交互时刻），兜住未来任何新路径的同类
    /// 误杀（诊断报告 §3.2 修法 3）。自动隐藏计时走
    /// scheduleControlsHide 自己的 5 秒复查、不经这里；
    /// 锁定走 setLocked 的直接置位、也不经这里。
    /// userInitiated（用户明确单击 toggle 隐藏）不吃
    /// 1 秒守门：守门只防程序路径误杀，用户刚唤出就
    /// 点空白要藏是明确意图，旧版吞掉表现为点了没反
    /// 应。双击第一拍的 toggle 同走此路，识别器确认
    /// 双击后 handleDoubleTap 仍会恢复显隐，不受影响
    private func hideControls(userInitiated: Bool = false) {
        guard secondaryPanel == nil else {
            noteControlsInteraction()
            return
        }
        guard userInitiated
            || Date().timeIntervalSince(controlsShownAt) >= 1 else {
            noteControlsInteraction()
            return
        }
        // 用户明确隐藏不给宽限，chrome 立即卸载
        controlsGraceActive = false
        controlsGraceWork?.cancel()
        withAnimation(PlayerPage.controlsAnim) {
            controlsVisible = false
        }
        hideWork?.cancel()
        noteControlsInteraction()
    }

    /// 控件自动隐藏（修复轮 11 第 3 项立 3 秒、修复轮 12
    /// 用户拍板延长为 5 秒并补 scrub/拖动守门与面板守门；
    /// 修复轮 15 改统一口径）：隐藏判据 = 距最后一次
    /// 控件层交互 ≥ 5 秒 + 到点守门（暂停、缓冲中、
    /// 未就绪、设置/选集面板开着、Menu 展开中、拖进度、
    /// 手势拖动中都不隐藏）。守门不过时顺延一个周期
    /// 重试，而不是直接放弃计时；交互不足 5 秒时按
    /// 剩余时间顺延，不整表重排。修复轮 16 再加两条
    /// 到点复查：控件已隐藏直接退出；距本次唤出
    /// （controlsShownAt）不足 5 秒绝不隐藏
    private func scheduleControlsHide() {
        scheduleControlsHide(after: 5)
    }

    private func scheduleControlsHide(after delay: TimeInterval) {
        hideGeneration += 1
        let generation = hideGeneration
        hideWork?.cancel()
        let work = DispatchWorkItem { [self] in
            // 代次校验：已被新一轮计时取代的孤儿计时作废
            guard generation == hideGeneration else { return }
            // 已隐藏还留着计时没有意义（修复轮 16）：
            // 直接退出，不再顺延重排
            guard controlsVisible else { return }
            // 距唤出不足 5 秒绝不隐藏（修复轮 16）：唤出
            // 时刻是唯一可信起点，按剩余时间顺延
            let sinceShown = Date().timeIntervalSince(controlsShownAt)
            if sinceShown < 5 {
                scheduleControlsHide(after: 5 - sinceShown)
                return
            }
            let elapsed = Date().timeIntervalSince(lastControlsInteraction)
            if elapsed < 5 {
                scheduleControlsHide(after: 5 - elapsed)
                return
            }
            // 切集卡在场/切集取址在途不自动隐藏：卡全
            // 屏拦截、取址无超时，控件一藏返回出口就没
            // 了（卡上点按可唤回，见 episodeSwitchCardLayer，
            // 这里再从源头不让它藏）
            if !engine.isPaused, engine.phase == .ready,
               !engine.isStalled, !showSettings, !showEpisodes,
               !controlsMenuOpen, secondaryPanel == nil,
               scrubValue == nil, dragKind == .none,
               episodeCard == nil, !switching {
                // 宽限转发：chrome 透明多挂 0.4 秒仍吃
                // 点按，隐藏瞬间落向按钮的一下直接执行
                // （见 controlsGraceActive），到点卸载
                controlsGraceActive = true
                controlsGraceWork?.cancel()
                let graceWork = DispatchWorkItem { [self] in
                    controlsGraceActive = false
                }
                controlsGraceWork = graceWork
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 0.4, execute: graceWork
                )
                withAnimation(PlayerPage.controlsAnim) {
                    controlsVisible = false
                }
            } else if controlsVisible {
                scheduleControlsHide()
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Menu 展开（各 Menu 的 label 点按经 simultaneousGesture
    /// 报到这里）：置守门标志，展开期间不隐藏；选项的
    /// action 都走 showControls 清标志。兜底：菜单被点
    /// 外部关闭且没走任何 action 时，30 秒后清标志、
    /// 恢复自动隐藏
    private func controlsMenuOpened() {
        controlsMenuOpen = true
        noteControlsInteraction()
        scheduleControlsHide()
        menuFlagWork?.cancel()
        let work = DispatchWorkItem { [self] in
            if controlsMenuOpen {
                controlsMenuOpen = false
                noteControlsInteraction()
                scheduleControlsHide()
            }
        }
        menuFlagWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    private func openSecondaryPanel(_ panel: SecondaryPanel) {
        if panel == .quality {
            loadSharedVariantsIfNeeded()
        }
        controlsMenuOpened()
        withAnimation(PlayerPage.panelAnim) {
            secondaryPanel = panel
        }
    }

    private func closeSecondaryPanel() {
        withAnimation(PlayerPage.panelAnim) {
            secondaryPanel = nil
        }
        controlsMenuOpen = false
        menuFlagWork?.cancel()
        showControls()
    }

    private func showHint(_ text: String) {
        hint = text
        hintWork?.cancel()
        let work = DispatchWorkItem { hint = nil }
        hintWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    private func showToast(_ text: String) {
        toast = text
        toastWork?.cancel()
        let work = DispatchWorkItem { toast = nil }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    private func setLocked(_ value: Bool) {
        // 上锁/解锁与控件显隐同一条曲线：锁钮
        // 图标替换、peek 层收起都跟这段动画走
        withAnimation(PlayerPage.controlsAnim) {
            locked = value
            lockPeek = false
        }
        // 锁定即结束自动隐藏宽限，透明 chrome 不留
        controlsGraceActive = false
        controlsGraceWork?.cancel()
        if value {
            withAnimation(PlayerPage.controlsAnim) {
                controlsVisible = false
            }
            showHint("已锁定，点屏幕显示锁图标")
        } else {
            showHint("已解锁")
            showControls()
        }
    }

    // MARK: 手势层

    private var gestureSurface: some View {
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            // 双击改 simultaneous（优化轮 ㉓）：此前双
            // 击是全页唯一的独占手势（.gesture），独占
            // 识别器在手势仲裁里优先级最高、要等它裁
            // 决才放行同场点按——控件第一次点按被拖住
            // /吞掉、要点第二次的温床。改与单击/拖动/
            // 长按同为 simultaneous：识别器只旁观、不
            // 仲裁放行，按钮点按一次到位。双击与单击
            // 的先后处理沿用轮 17 的 lastDoubleTapAt
            // 跳过机制（本就按 simultaneous 顺序不定设
            // 计）。控件层在手势层之上、按钮均为普通
            // Button，点按不经本层
            .simultaneousGesture(
                SpatialTapGesture(count: 2)
                    .onEnded { value in handleDoubleTap(at: value.location) }
            )
            .simultaneousGesture(
                SpatialTapGesture(count: 1)
                    .onEnded { value in handleSingleTap(at: value.location) }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in handleDragChanged(value) }
                    .onEnded { value in handleDragEnded(value) }
            )
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45, maximumDistance: 12)
                    .sequenced(
                        before: DragGesture(
                            minimumDistance: 0, coordinateSpace: .local
                        )
                    )
                    .onChanged { value in
                        // 长按倍速落点分区（修复轮 26，用户
                        // 定）：改用带落点的序贯手势——序列
                        // 第二段给出按下位置，落点在倍速区
                        // 内才触发；开关守门（修复轮 20）与
                        // 分区判定都在 beginBoost 一处
                        if case .second(_, let drag?) = value,
                           !boostPressTracked {
                            boostPressTracked = true
                            if boostZoneAllows(at: drag.startLocation) {
                                beginBoost()
                            }
                        }
                    }
                    .onEnded { _ in
                        boostPressTracked = false
                        endBoost()
                    }
            )
    }

    /// 长按倍速开始（修复轮 20 开关守门 + 修复轮 26
    /// 分区）：开关关、锁定、未就绪、暂停中都不触发
    private func beginBoost() {
        guard settings.longPressBoostEnabled, !locked, secondaryPanel == nil,
              engine.phase == .ready, !engine.isPaused else { return }
        boostActive = true
        Haptics.selection()
        engine.applyTransientRate(Float(settings.boostSpeed))
        showControls()
    }

    /// 手势取消兜底复位：DragGesture/长按序贯手势
    /// 被系统取消（退后台、转屏、来电横幅等）时
    /// onEnded 不回调，boostActive/dragKind 会永久
    /// 卡住——倍速不恢复、自动隐藏被 dragKind 守门
    /// 挡死、单击被 boostActive 吞。scenePhase 离
    /// 开 active 与尺寸变化时强制复位到静止态
    private func resetGestureState() {
        boostPressTracked = false
        if boostActive {
            boostActive = false
            engine.applyTransientRate(engine.playbackRate)
        }
        dragKind = .none
        dragSeekTarget = nil
        levelBadge = nil
        episodeHint = nil
        scrubReleaseWork?.cancel()
        scrubValue = nil
        isScrubbingProgress = false
        // 跟手切集卡未定格（拖动中途被取消）：弹回
        // 清卡；已定格的卡是切集在途，不动
        if episodeCard != nil, !episodeCardSettled {
            cancelEpisodeSwipe()
        }
    }

    /// 长按倍速结束：恢复常速（只在真正触发过时）
    private func endBoost() {
        guard boostActive else { return }
        boostActive = false
        boostEndedAt = Date()
        engine.applyTransientRate(engine.playbackRate)
    }

    /// 三场景手势布局（2026-12-16 用户定）：按窗口方向
    /// × 视频画幅分——横版视频竖屏播（画面只占中间一
    /// 条带、上下大黑边）、横版视频横屏播（全屏宽）、
    /// 竖版视频竖屏播（全屏高窄）。双击三区与长按倍速
    /// 的横/纵范围随场景走，不再一刀切按整屏算。画幅
    /// 未知或竖版视频横屏播回落通用布局
    private enum GestureScene {
        case landscapeInPortrait
        case landscapeInLandscape
        case portraitInPortrait
        case generic
    }

    private var gestureScene: GestureScene {
        let size = windowSize
        guard size.width > 0, size.height > 0 else { return .generic }
        let video = engine.activeKernel == .software
            ? engine.softwarePresentationSize
            : engine.presentationSize
        guard video.width > 0, video.height > 0 else { return .generic }
        let windowLandscape = size.width > size.height
        let videoLandscape = video.width > video.height
        switch (windowLandscape, videoLandscape) {
        case (false, true): return .landscapeInPortrait
        case (true, true): return .landscapeInLandscape
        case (false, false): return .portraitInPortrait
        case (true, false): return .generic
        }
    }

    /// 双击快进/快退方向：-1 快退、+1 快进、nil 中央
    /// 播/停。场景分配——
    /// 横版竖屏：只在画面带内（上下各放宽 24pt 容错）
    /// 按画面宽 30/40/30 分三区，黑边双击只播/停不
    /// 快进（点黑边多为唤控件，误快进最恼人）；
    /// 横版横屏：屏宽拇指够得着，25/50/25 中央播/停
    /// 区放大，且只在垂直 12%–88% 内快进，贴顶/底栏
    /// 双击只播/停；
    /// 竖版竖屏：屏窄两侧要够宽才好点，35/30/35，
    /// 垂直 12%–88% 内快进（避顶栏与底部信息/进度区）
    private func doubleTapSeekDirection(at location: CGPoint) -> Double? {
        let size = windowSize.width > 0
            ? windowSize : UIScreen.main.bounds.size
        switch gestureScene {
        case .landscapeInPortrait:
            // 裁切/拉伸档画面矩形可超出窗口，三区按
            // 可见部分算，避免快进区被裁到屏外
            let rect = videoRect(in: size)
                .intersection(CGRect(origin: .zero, size: size))
            guard rect.width > 0, rect.height > 0,
                  location.y >= rect.minY - 24,
                  location.y <= rect.maxY + 24 else { return nil }
            let x = location.x - rect.minX
            if x < rect.width * 0.3 { return -1 }
            if x > rect.width * 0.7 { return 1 }
            return nil
        case .landscapeInLandscape:
            guard location.y >= size.height * 0.12,
                  location.y <= size.height * 0.88 else { return nil }
            if location.x < size.width * 0.25 { return -1 }
            if location.x > size.width * 0.75 { return 1 }
            return nil
        case .portraitInPortrait:
            guard location.y >= size.height * 0.12,
                  location.y <= size.height * 0.88 else { return nil }
            if location.x < size.width * 0.35 { return -1 }
            if location.x > size.width * 0.65 { return 1 }
            return nil
        case .generic:
            if location.x < size.width * 0.3 { return -1 }
            if location.x > size.width * 0.7 { return 1 }
            return nil
        }
    }

    /// 落点是否在长按倍速区内（修复轮 26 立、2026-12-16
    /// 三场景重划）：长按靠时长与点按区分（0.45 秒），
    /// 与双击区重叠不冲突；横向仍按设置（中央带/两侧
    /// 条，宽 = boostZoneWidth 占比），纵向随场景——
    /// 横版竖屏：上下黑边正是拇指长按的好位置且不遮
    /// 画面，纵向不限（只避控件区）；
    /// 横版横屏：垂直 20%–85%，避顶栏弹幕与底栏；
    /// 竖版竖屏：垂直 18%–82%，避顶栏与底部信息区，
    /// 长按落中下段拇指区
    private func boostZoneAllows(at point: CGPoint) -> Bool {
        let size = windowSize
        guard size.width > 0, size.height > 0 else { return false }
        if isControlsZone(point) { return false }
        switch gestureScene {
        case .landscapeInPortrait:
            break
        case .landscapeInLandscape:
            guard point.y >= size.height * 0.2,
                  point.y <= size.height * 0.85 else { return false }
        case .portraitInPortrait:
            guard point.y >= size.height * 0.18,
                  point.y <= size.height * 0.82 else { return false }
        case .generic:
            break
        }
        let fraction = CGFloat(
            min(max(settings.boostZoneWidth, 0.1), 0.8)
        )
        if settings.boostZone == "sides" {
            // 横版竖屏黑边放行后不再叠 25%–75% 限制，
            // 其余场景的纵向范围已在上面按场景收过
            if gestureScene == .generic {
                guard point.y >= size.height * 0.25,
                      point.y <= size.height * 0.75 else { return false }
            }
            return point.x <= size.width * fraction
                || point.x >= size.width * (1 - fraction)
        }
        let margin = size.width * (1 - fraction) / 2
        return point.x >= margin && point.x <= size.width - margin
    }

    /// 横屏中间区域判定（修复轮 26，用户定）：横屏中
    /// 间带（宽 = boostZoneWidth 占比）上下滑换集，
    /// 两侧保持亮度（左）/ 音量（右）竖滑
    private func isLandscapeCenter(point: CGPoint, width: CGFloat) -> Bool {
        let fraction = CGFloat(
            min(max(settings.boostZoneWidth, 0.1), 0.8)
        )
        let margin = width * (1 - fraction) / 2
        return point.x >= margin && point.x <= width - margin
    }

    /// 单击 toggle（修复轮 16 改即时、修复轮 17 去序列
    /// 猜测）：单击立即 toggle，不再凭时间窗猜「这是不
    /// 是双击的第二拍」——轮 16 的猜测路径会把唤出控件
    /// 后 0.4 秒内的跟随点按误判成双击第二拍、瞬间把
    /// 控件恢复成隐藏（诊断报告 §3.2 定案）。双击是否
    /// 成立只认识别器：确认后由 handleDoubleTap 开头
    /// 撤销第一拍的 toggle。toggle 前先记下当前显隐，
    /// 供那次撤销使用；隐藏走 hideControls 的 1 秒
    /// 最小驻留守门
    /// 点按是否落在控件区（顶/底栏、中间左侧锁钮）：
    /// 手势层与按钮同时收到点按时，控件区一律让按钮
    /// 自己处理，单击不 toggle、双击不播停/快进
    private func isControlsZone(_ location: CGPoint) -> Bool {
        guard controlsVisible, !locked else { return false }
        let size = windowSize
        guard size.height > 0 else { return false }
        if location.y < windowSafeInsets.top + 64 { return true }
        // 底部区按胶囊实际高度判（横屏进度行 44 +
        // 工具栏 48 + 间距/内边距 ≈ 110；竖屏控制行
        // 44 + 进度行 44 + 集数行 44 + 内边距 ≈ 150，
        // 再加安全区底）：旧版一律底部 230pt 全宽，
        // 横屏（高约 390）屏幕中心都落进区内，控件
        // 显示时单击/双击/长按倍速全被吞。胶囊外点
        // 按按钮本就不存在，手势照常 toggle/播停
        let bottomCapsuleHeight: CGFloat =
            size.height > size.width ? 88 : 88
        if location.y > size.height - windowSafeInsets.bottom
            - bottomCapsuleHeight {
            return true
        }
        return location.x < 76
            && abs(location.y - size.height / 2) < 60
    }

    private func handleSingleTap(at location: CGPoint) {
        // 二级面板开着时全屏手势一律让行，面板遮罩/行按钮独占
        guard secondaryPanel == nil else { return }
        if boostActive { return }
        if let boostEndedAt, Date().timeIntervalSince(boostEndedAt) < 0.3 {
            return
        }
        if isControlsZone(location) {
            noteControlsInteraction()
            return
        }
        let now = Date()
        // 双击已先行处理：本拍是它的第二拍，跳过
        // （修复轮 17：跳过窗口由 0.4 秒收紧到 0.25 秒）
        if let lastDoubleTapAt,
           now.timeIntervalSince(lastDoubleTapAt) < 0.25 {
            return
        }
        controlsVisibleBeforeDoubleTap = controlsVisible
        if locked {
            withAnimation(PlayerPage.controlsAnim) {
                lockPeek.toggle()
            }
            if lockPeek { showHint("已锁定，点击锁图标解锁") }
            return
        }
        controlsMenuOpen = false
        if controlsVisible {
            // 用户明确单击：不吃 1 秒最小驻留守门
            hideControls(userInitiated: true)
        } else {
            showControls()
        }
    }

    private func handleDoubleTap(at location: CGPoint) {
        guard secondaryPanel == nil, !boostActive else { return }
        // 控件区双击让按钮处理，不播停/快进抢动作
        if isControlsZone(location) {
            noteControlsInteraction()
            return
        }
        // 显隐恢复（修复轮 17）：双击已被识别器确认，
        // 第一拍单击的 toggle 在这里撤销——恢复到双击
        // 前的显隐。恢复为显形走 showControls 重新计时；
        // 恢复为隐藏直接置位（这是用户明确完成的双击
        // 动作，不受 hideControls 的 1 秒驻留守门拦截，
        // 守门只防误判路径）。中央双击的播/停分支末尾
        // 仍会 showControls，与旧行为一致
        lastDoubleTapAt = Date()
        if controlsVisibleBeforeDoubleTap {
            if !controlsVisible { showControls() }
        } else if controlsVisible {
            withAnimation(PlayerPage.controlsAnim) {
                controlsVisible = false
            }
            hideWork?.cancel()
            noteControlsInteraction()
        }
        guard !locked else { return }
        // 双击三区按三场景分配（见 doubleTapSeekDirection）：
        // 两侧快退/快进、中央播/停；长按倍速靠 0.45 秒
        // 时长区分、与三区重叠不冲突
        if settings.doubleTapSeek,
           let direction = doubleTapSeekDirection(at: location) {
            Haptics.tap()
            if streakDirection != direction {
                streakSeconds = 0
                streakDirection = direction
            }
            streakSeconds += 10
            // 立即 seek（不再等 0.7 秒攒批，观感卡顿）：
            // 引擎 currentTime 已钉到上次目标，连点在此
            // 基础上累加；软件内核队列深度 1 只追最新，
            // 系统内核 cancelPendingSeeks 后直达最新
            engine.seek(to: engine.currentTime + direction * 10)
            scheduleStreakClear()
        } else {
            Haptics.tap()
            engine.togglePlayPause()
            showControls()
        }
    }

    @State private var streakWork: DispatchWorkItem?

    /// 双击连点提示清零（seek 已即时发出，这里只
    /// 管气泡停留 0.7 秒）
    private func scheduleStreakClear() {
        streakWork?.cancel()
        let work = DispatchWorkItem {
            streakSeconds = 0
            streakDirection = 0
        }
        streakWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    private func handleDragChanged(_ value: DragGesture.Value) {
        guard !locked, secondaryPanel == nil else { return }
        let size = UIScreen.main.bounds.size
        if dragKind == .none {
            let horizontal = abs(value.translation.width) > abs(value.translation.height)
            if horizontal {
                dragKind = .seek
                dragStartPosition = engine.currentTime
            } else if size.height > size.width,
                      let session, session.canNext || session.canPrevious {
                // 竖屏切集（修复轮 11 第 2 项）：Flutter
                // 竖屏页本体就是整页竖向 PageView，上下滑
                // 恒为切集、与「滑动切集」设置无关——原生
                // 旧版把切集藏在设置仲裁后（默认被亮度/
                // 音量挡住），真机表现为手势缺失。竖屏多集
                // 会话优先切集；横屏保持原仲裁（亮度/音量
                // 设置优先，其次设置开的切集）。阈值与
                // 提示沿用既有切集实现（60pt、松手生效）
                dragKind = .episode
            } else if size.width > size.height,
                      let session, session.canNext || session.canPrevious,
                      isLandscapeCenter(
                          point: value.startLocation, width: size.width
                      ) {
                // 横屏中间区域切集（修复轮 26，用户定）：
                // 横屏左右保持亮度（左）/ 音量（右）竖滑，
                // 中间带上下滑换集——排在亮度/音量仲裁
                // 之前按落点分流
                dragKind = .episode
            } else if settings.swipeLevels {
                let brightness = value.startLocation.x < size.width / 2
                dragKind = .level(
                    brightness: brightness,
                    start: brightness
                        ? Double(UIScreen.main.brightness)
                        : Double(SystemVolumeView.currentVolume)
                )
            } else if settings.swipeEpisodes {
                dragKind = .episode
            } else {
                return
            }
            // 手指真拖动了就不再是原地长按（修复轮 26）：
            // 倍速中的拖动先收倍速，手势按拖动走
            if boostActive {
                boostPressTracked = false
                endBoost()
            }
        }
        switch dragKind {
        case .seek:
            let span = min(engine.duration, 120)
            guard engine.duration > 0, span > 0 else { return }
            let delta = Double(value.translation.width / size.width) * span
            let raw = min(max(0, dragStartPosition + delta), engine.duration)
            let q = (raw * 2).rounded() / 2
            if dragSeekTarget == nil || abs((dragSeekTarget ?? 0) - q) >= 0.5 {
                dragSeekTarget = q
                // 横滑拖动预取落点分片（网飞猫 seek 无感）
                engine.prefetchSeekTarget(q)
            }
        case .level(let brightness, let start):
            let fraction = min(max(0, start - Double(value.translation.height / size.height)), 1)
            if brightness {
                UIScreen.main.brightness = CGFloat(fraction)
                levelBadge = ("sun.max.fill", fraction)
            } else {
                SystemVolumeView.setVolume(Float(fraction))
                levelBadge = (fraction == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", fraction)
            }
        case .episode:
            guard let session else { return }
            if value.translation.height < -60 {
                episodeHint = session.canNext ? "松手播放下一集" : "已经是最后一集"
            } else if value.translation.height > 60 {
                episodeHint = session.canPrevious ? "松手播放上一集" : "已经是第一集"
            } else {
                episodeHint = nil
            }
            // 跟手滑动（修复轮 25）：位移越过 8pt 且
            // 方向上有目标集时建卡，画面与卡按位移联
            // 动（只许朝目标方向滑，不许反向拖过头）
            let dy = value.translation.height
            if episodeCard == nil, abs(dy) > 8 {
                if dy < 0, session.canNext {
                    let target = session.index + 1
                    if session.episodeLabels.indices.contains(target) {
                        episodeCardGeneration += 1
                        episodeCard = EpisodeSwitchCard(
                            targetIndex: target,
                            label: session.episodeLabels[target],
                            isNext: true, baseOffset: slideSpan
                        )
                        episodeCardSettled = false
                        episodeCardOpacity = 1
                    }
                } else if dy > 0, session.canPrevious {
                    let target = session.index - 1
                    if session.episodeLabels.indices.contains(target) {
                        episodeCardGeneration += 1
                        episodeCard = EpisodeSwitchCard(
                            targetIndex: target,
                            label: session.episodeLabels[target],
                            isNext: false, baseOffset: -slideSpan
                        )
                        episodeCardSettled = false
                        episodeCardOpacity = 1
                    }
                }
            }
            if let card = episodeCard {
                if card.isNext {
                    episodeSlideOffset = max(-slideSpan, min(0, dy))
                } else {
                    episodeSlideOffset = max(0, min(slideSpan, dy))
                }
            }
        case .none:
            break
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value) {
        defer {
            dragKind = .none
            dragSeekTarget = nil
            levelBadge = nil
            episodeHint = nil
        }
        guard !locked else { return }
        switch dragKind {
        case .seek:
            if let target = dragSeekTarget {
                engine.seek(to: target)
            }
        case .episode:
            // 松手（修复轮 25）：过阈值走滑动效提交，
            // 未达阈值画面与卡一起弹回
            if value.translation.height < -60 {
                commitEpisodeSwipe(previous: false)
            } else if value.translation.height > 60 {
                commitEpisodeSwipe(previous: true)
            } else {
                cancelEpisodeSwipe()
            }
        default:
            break
        }
        showControls()
    }

    // MARK: 中央状态层

    @ViewBuilder
    private var centerOverlays: some View {
        // 单圈统一（用户定）：装载与缓冲共用同一只
        // 转圈、钉在同一位置，只渲染一次。旧版两套
        // 分支各出一圈——装载圈在文案上方、缓冲圈在
        // 正中，状态一切换就双圈跳位；且缓冲分支没
        // 吃切集卡/切集装载/小窗的抑制，切集时会在
        // 卡上再叠一圈。现在抑制口径一处判定：切集
        // 卡在场（修复轮 25）、切集装载在途（无卡的
        // 自动连播，2.2.1 线 B）、小窗激活时都不出
        // 圈，画面留上一集末帧、新集就绪直接交接
        let suppressed: Bool = episodeCard != nil
            || switchLoadActive
            || pipBridge.isActive
            || softwarePipBridge.isActive
        let loading: Bool = engine.phase == .loading
            || initialResolving
        // 停滞提示在场也出圈（243）：解码停滞时
        // timeControlStatus 可能仍报 playing、
        // isStalled 为假，旧版画面定格无圈无字；
        // 引擎冻结满 3 秒发布 stallHintText 后
        // 这里与缓冲停滞同圈同位呈现
        let stalled: Bool = (engine.isStalled
            || !engine.stallHintText.isEmpty)
            && !engine.isPaused
        if engine.phase == .failed {
            failureOverlay
        } else if (loading || stalled), !suppressed {
            ZStack {
                // 入口封面在场时已压暗 0.45，不再叠
                // 0.55 黑遮罩把封面压没（转场衔接）
                if loading, !entryCoverVisible {
                    // 遮罩只压暗不吃手势：旧版全屏拦截，
                    // 加载/缓冲期间单击唤控件、双击播停
                    // 全被吞（控件层在上但手势层在遮罩
                    // 之下）。关命中后点按穿透到手势层，
                    // 仅下方返回按钮保留命中
                    Color.black.opacity(0.55)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                // 唯一一只圈：装载/缓冲同位同形，状态
                // 切换不换圈、不跳位；圈本体同样不吃
                // 手势（缓冲时点圈位置也要能播停/唤控件）
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .allowsHitTesting(false)
                if loading {
                    // 文案与返回挂在圈下方（偏移定位），
                    // 不参与圈的居中排版，圈位恒定
                    VStack(spacing: 12) {
                        Text(engine.loadingMessage)
                            .font(.subheadline)
                            .foregroundStyle(.white)
                            .allowsHitTesting(false)
                        // 加载态常驻返回：本页是
                        // fullScreenCover 呈现、没有手势
                        // 退出，旧版加载遮罩上没有任何出
                        // 口，加载久等时用户被困在黑屏里
                        // 出不去。动作与失败页「返回」一致
                        Button("返回") {
                            saveProgressNow()
                            engine.pause()
                            dismiss()
                        }
                        .buttonStyle(.glass)
                    }
                    .offset(y: 76)
                } else if !engine.stallHintText.isEmpty {
                    // 停滞文案（243）：与 loading 文案
                    // 同槽位同偏移，圈位不跳；只加字
                    // 不加钮、不吃手势，短缓冲引擎不
                    // 发布文案故不出字防闪烁
                    Text(engine.stallHintText)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .shadow(
                            color: .black.opacity(0.6),
                            radius: 4)
                        .allowsHitTesting(false)
                        .offset(y: 52)
                }
            }
        }
    }

    private var failureOverlay: some View {
        ZStack {
            Color.black.opacity(0.9).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "play.slash")
                    .font(.system(size: 40))
                    .foregroundStyle(.white.opacity(0.8))
                Text("暂时无法播放")
                    .font(.headline)
                    .foregroundStyle(.white)
                if engine.lockedEpisode == nil {
                    Text(engine.failureText)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                // 锁集呈现：源不交叉，只简短提示
                // 已锁定，不弹官方解锁、不出同剧行
                if engine.lockedEpisode != nil {
                    Text("该集已锁定")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .onAppear { Haptics.error() }
                }
                HStack(spacing: 12) {
                    Button(activeRequest.isLocal ? "重试本地播放" : "重试") {
                        engine.retryFromUI(fromStart: false)
                    }
                    .buttonStyle(.glassProminent)
                    if engine.currentTime > 0 {
                        Button("从头播放") {
                            engine.retryFromUI(fromStart: true)
                        }
                        .buttonStyle(.glass)
                    }
                    if activeRequest.isLocal, let session,
                       let fallback = session.onlineFallback {
                        Button("改为在线播放") {
                            Task {
                                if let online = await fallback(session) {
                                    currentRequest = online
                                    engine.load(online, autoplay: true)
                                } else {
                                    // 取址失败须反馈，旧版 nil
                                    // 静默、点了毫无反应
                                    showToast(
                                        session.lastError
                                            ?? "在线播放加载失败，请重试"
                                    )
                                }
                            }
                        }
                        .buttonStyle(.glass)
                    }
                }
                // 原生失败回网页兜底（181）：截流会话
                // 恢复链无址，失败页给回官方网页的路，
                // 不把用户困在失败页只能返回详情重找
                if let session, let webFallback = session.onWebFallback {
                    Button("回网页播放") {
                        saveProgressNow()
                        engine.pause()
                        webFallback(session)
                        dismiss()
                    }
                    .buttonStyle(.glass)
                }
                Button("返回") {
                    saveProgressNow()
                    engine.pause()
                    dismiss()
                }
                .buttonStyle(.glass)
                Text(AppVersion.display)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(24)
        }
    }

    /// 暂停标记：竖屏对齐 Flutter 竖屏页——屏幕中央 72pt
    /// 玻璃量级圆钮；横屏保持修复轮 2 对齐横屏页的右下
    /// 68pt（右 20 / 底 92）。
    private var pausedMark: some View {
        GeometryReader { proxy in
            let portrait = proxy.size.height > proxy.size.width
            if portrait {
                ZStack {
                    Button {
                        engine.playFromUserCommand()
                        showControls()
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(.white)
                            .frame(width: 72, height: 72)
                            .glassEffect(.clear, in: Circle())
                    }
                    .buttonStyle(PlayerPressButtonStyle())
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            } else {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            engine.playFromUserCommand()
                            showControls()
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(.white)
                                .frame(width: 68, height: 68)
                                .glassEffect(.clear, in: Circle())
                        }
                        .buttonStyle(PlayerPressButtonStyle())
                        .padding(.trailing, 20)
                        .padding(.bottom, 92)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var badges: some View {
        GeometryReader { proxy in
            let insets = windowSafeInsets
            let portrait = proxy.size.height > proxy.size.width
            // 顶部徽章位置对齐 Flutter：倍速徽章 top = 安全区
            // 顶 + 76（旧版写死 64，与顶栏间距随设备漂移）；
            // toast 悬在底部控件块上方（竖屏 = 安全区底 + 132）
            // 两个边距用 let + 立即执行闭包（CI
            // 补丁 4）：ViewBuilder 闭包内不许放赋
            // 值语句，补丁 3 的 var + if 赋值在此
            // 报 type '()' cannot conform to
            // 'View'；取值不变——竖屏 安全区顶
            // +76 / 安全区底+132，横屏 64/120
            let topPad: CGFloat = {
                if portrait {
                    return insets.top + 76
                }
                return 64
            }()
            let toastPad: CGFloat = {
                if portrait {
                    return insets.bottom + 92
                }
                return 92
            }()
            VStack {
                if boostActive {
                    badgeCapsule("倍速播放中")
                        .padding(.top, topPad)
                } else if let hint {
                    badgeCapsule(hint)
                        .padding(.top, topPad)
                }
                Spacer()
                if streakSeconds > 0 {
                    badgeCapsule(streakDirection > 0
                        ? "快进 \(Int(streakSeconds)) 秒"
                        : "快退 \(Int(streakSeconds)) 秒")
                } else if let target = dragSeekTarget {
                    badgeCapsule("\(clockText(target)) / \(clockText(engine.duration))")
                } else if let scrub = scrubValue, !isScrubbingProgress {
                    // 进度条拖动目标时间气泡（优化轮
                    // ㉔）：与全屏拖动的气泡同款
                    badgeCapsule("\(clockText(scrub)) / \(clockText(engine.duration))")
                } else if let levelBadge {
                    HStack(spacing: 10) {
                        Image(systemName: levelBadge.icon)
                        ProgressView(value: levelBadge.fraction)
                            .frame(width: 120)
                            .tint(.white)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .glassEffect(.clear, in: Capsule())
                } else if let episodeHint {
                    badgeCapsule(episodeHint)
                }
                Spacer()
                if let toast {
                    badgeCapsule(toast)
                        .padding(.bottom, toastPad)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func badgeCapsule(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.clear, in: Capsule())
    }

    // MARK: 顶部栏与底部控件

    /// 控件层（修复轮 3 按 Flutter 播放页逐项对位位置/安全区）：
    /// 旧实现整层 ignoresSafeArea 后只给顶栏 10pt、底栏 10pt
    /// 固定边距，顶栏撞灵动岛区域、底栏压在 Home 指示条上。
    /// 现在渐变罩仍全出血（尺寸对齐 Flutter：竖屏 130/220、
    /// 横屏 110/150），但顶/底栏本体按真实安全区落位：
    /// 顶栏 top = 安全区顶（Flutter header 的 Positioned
    /// top = padding.top、高 48），底栏 bottom = 安全区底。
    /// 修复轮 19：顶栏收成左右两个玻璃胶囊（左 = 返回 +
    /// 剧名，右 = 网速/时钟/小窗/设置），竖屏底栏把控制
    /// 块与集数条合并成一个玻璃胶囊（控制行 + 进度行 +
    /// 「第 X 集」小字行），不再有第二条分离的宽条；
    /// 横屏工具栏同样收进一个胶囊。栏体布局尺寸钉死
    /// 窗口（见 windowSize），不吃协商尺寸。
    /// 修复轮 21（条目 4）：顶/底栏胶囊、锁钮、暂停钮、
    /// 徽章的玻璃由 .regular 改 .clear，与首页悬浮页头
    /// 同透明度（2.0.4 真机反馈播放页控件偏实偏灰）。
    private var chrome: some View {
        GeometryReader { proxy in
            // 注意：本 GeometryReader 自带 ignoresSafeArea，
            // proxy.safeAreaInsets 恒为 0，定位只能用
            // windowSafeInsets（UIKit key window，修复轮 6）
            let insets = windowSafeInsets
            // 布局尺寸钉死窗口（修复轮 19）：proxy 是
            // body ZStack 的协商尺寸，会被同 ZStack 的
            // 播放表面（UIViewRepresentable，fitting
            // 尺寸随视频维度走）撑大——2.0.2 真机实测
            // ≈540pt（屏宽 402），控件按它布局后居中
            // 裁切、顶/底栏两侧溢出。窗口尺寸取不到时
            // 才回落 proxy 实测值
            // 形态用 let + 立即执行闭包（CI 补丁 4）：
            // ViewBuilder 闭包内不许放赋值语句，补
            // 丁 3 的 var + if 赋值在此报 type '()'
            // cannot conform to 'View'；取值不变
            let layoutSize: CGSize = {
                if windowSize.width > 0 {
                    return windowSize
                }
                return proxy.size
            }()
            let portrait: Bool =
                layoutSize.height > layoutSize.width
            // 渐变罩高度先落本地量（CI 补丁 3）：原为
            // .frame(height:) 实参里的三目，与 735 行
            // 超时同形状，一并拆开（取值不变：竖屏
            // 130/220、横屏 110/150）
            // 形态用 let + 立即执行闭包（CI 补丁 4）：
            // 与同闭包的 layoutSize 同理，ViewBuilder
            // 内不许放赋值语句（CI 本轮未报到这两处，
            // 同形隐患一并清）；取值不变
            let topGradientHeight: CGFloat = {
                if portrait {
                    return 130
                }
                return 110
            }()
            let bottomGradientHeight: CGFloat = {
                if portrait {
                    return 140
                }
                return 110
            }()
            // 横屏边距修正（修复轮 25）：横屏时窗口安
            // 全区顶多为 0，顶栏胶囊直接贴屏边（用户
            // 截图实证）；且挖孔只在一侧、左右边距天
            // 然不对称。横屏一律：顶边距保底 10、左右
            // 取两侧安全区的较大值对称施加。竖屏维持
            // 既有取值一字不变
            let padTop: CGFloat = {
                if portrait {
                    return insets.top
                }
                return max(insets.top, 10)
            }()
            let padLeading: CGFloat = {
                if portrait {
                    return insets.leading
                }
                return max(insets.leading, insets.trailing)
            }()
            let padTrailing: CGFloat = {
                if portrait {
                    return insets.trailing
                }
                return max(insets.leading, insets.trailing)
            }()
            let lockLeading: CGFloat = {
                if portrait {
                    return insets.leading + 10
                }
                return max(insets.leading, insets.trailing) + 10
            }()
            // 默认居中对齐：栏体钉死窗口尺寸后靠它在
            // 协商层内双向居中、与窗口中心重合（修复轮 19）
            ZStack {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.black.opacity(0.45), .clear],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: topGradientHeight)
                    Spacer()
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.78)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: bottomGradientHeight)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)

                // 顶/底栏本体钉死窗口尺寸并在 ZStack 内
                // 居中：协商层比窗口宽时，居中点与窗口
                // 中心重合，栏体正好落回屏内（修复轮 19）
                VStack(spacing: 0) {
                    topBar(portrait: portrait)
                    Spacer()
                    if portrait {
                        portraitBottomCapsule
                    } else {
                        bottomControls
                    }
                }
                .padding(.top, padTop)
                .padding(.bottom, insets.bottom + 2)
                .padding(.leading, padLeading)
                .padding(.trailing, padTrailing)
                .frame(width: layoutSize.width, height: layoutSize.height)

                // 竖屏小窗移到画面右侧、与左锁同高
                // 对称（预览图定版）；横屏小窗仍在
                // 底部工具栏最右，这里不出，横屏
                // 控件不改。左右边距同取 lockLeading
                // 保证对称（竖屏即安全区左+10，
                // 右侧同值）
                HStack {
                    lockButton(peekOnly: false)
                    Spacer()
                    if portrait {
                        portraitSidePipButton
                    }
                }
                .padding(.leading, lockLeading)
                .padding(.trailing, lockLeading)
                .frame(width: layoutSize.width, height: layoutSize.height)
            }
        }
        .ignoresSafeArea()
        // 控件层任意点按都重置隐藏计时（修复轮 12，
        // 对齐 Flutter：控件区 onPointerDown 一律
        // _scheduleHide 重排）：旧版只在「动作完成」
        // 后重置——点开倍速/清晰度菜单慢慢挑时计时
        // 照走，菜单还没选完控件先没了。锁定态除外：
        // 锁钮点按要走 setLocked 的隐藏路径，两边
        // 谁先谁后结果都一致（先点锁则此处跳过，
        // 先此处则锁钮随后把控件收掉）
        .simultaneousGesture(
            TapGesture().onEnded {
                if !locked { showControls() }
            }
        )
    }

    /// 顶栏（修复轮 19 胶囊合并）：只剩左右两个玻璃
    /// 胶囊——左胶囊 = 返回 + 剧名（主标题，剧名全名
    /// 只在这里出现，用户 21:13 定），右胶囊 = 网速 /
    /// 时钟 / 小窗 / 设置。旧版每个按钮各自 .glass
    /// 按钮样式：样式自带内边距把每个按钮的布局尺寸
    /// 撑到 ≈67pt（真机量得相邻按钮中心距 75 = 67+8），
    /// 是顶栏拥挤溢出的放大器；现按钮改 plain、视觉
    /// 尺寸由胶囊统一管（胶囊高 44，图标命中框 38×44，
    /// 44 是命中高不是视觉直径，字形 16pt）
    /// 横屏标题限宽（CI 补丁 3 从 topBar 的 .frame
    /// 实参里抽出）：原为「比较 + 三目」嵌在修饰符
    /// 实参中，与历次类型检查超时同形状；取值
    /// 不变——横屏 200、竖屏 nil（不限制）
    private var titleMaxWidth: CGFloat? {
        if windowSize.width > windowSize.height {
            return 200
        }
        // 242 竖屏标题限宽130：长剧名截断，顶左右胶囊
        // 之间保住缝，不再贴一起
        return 130
    }

    /// 顶栏分流：竖屏走预览图定版的一整块，
    /// 横屏走原左右双胶囊一字不改（横屏控件
    /// 不改坏）
    @ViewBuilder
    private func topBar(portrait: Bool) -> some View {
        if portrait {
            portraitTopBar
        } else {
            landscapeTopBar
        }
    }

    /// 竖屏顶栏（预览图定版）：连成一整块胶囊
    /// ——左返回+片名、中间网速一行、右月亮+
    /// 设置；删时钟显示（showClock 只管横屏，
    /// 竖屏不再出时间）。网速关/为空时中间留
    /// 空不假显，整块形态不变
    private var portraitTopBar: some View {
        HStack(spacing: 2) {
            Button {
                saveProgressNow()
                engine.pause()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            Text(displayTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .shadow(color: .black.opacity(0.6), radius: 4)
                // 长片名截断，给中间网速与右组
                // 留位，整块不溢出
                .frame(maxWidth: 150, alignment: .leading)
            Spacer(minLength: 8)
            if settings.showNetworkSpeed,
               !engine.networkSpeedText.isEmpty {
                Text(engine.networkSpeedText)
                    .font(.system(size: 14).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    .fixedSize()
            }
            Spacer(minLength: 8)
            sleepMenuView(height: 40)
            Button {
                showSettings = true
                showControls()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
        }
        .padding(.leading, 2)
        .padding(.trailing, 2)
        .frame(height: 40)
        .glassEffect(.clear, in: Capsule())
        .padding(.horizontal, 14)
        .foregroundStyle(.white)
        .buttonStyle(PlayerPressButtonStyle())
    }

    private var landscapeTopBar: some View {
        HStack(spacing: 6) { // 242 顶胶囊间距收6+Spacer保缝
            HStack(spacing: 2) {
                Button {
                    saveProgressNow()
                    engine.pause()
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 40, height: 40) // 240 顶胶囊44->40
                        .contentShape(Rectangle())
                }
                Text(displayTitle)
                    .font(.system(size: 15, weight: .semibold)) // 240 标题16->15
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.6), radius: 4)
                    // 横屏标题限宽（修复轮 20，条目 6）：长
                    // 剧名不得把右胶囊挤出屏，横屏时标题
                    // 最宽 200、超出截断；竖屏不限制（与
                    // 2.0.3 已验好的形态一致）
                    .frame(
                        maxWidth: titleMaxWidth,
                        alignment: .leading
                    )
            }
            .padding(.leading, 2)
            .padding(.trailing, 10)
            .frame(height: 40) // 240 左胶囊高44->40
            .glassEffect(.clear, in: Capsule())

            Spacer(minLength: 8) // 242 顶左右胶囊保缝≥20

            HStack(spacing: 2) {
                if settings.showNetworkSpeed,
                   !engine.networkSpeedText.isEmpty {
                    Text(engine.networkSpeedText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.leading, 10)
                }
                if settings.showClock {
                    TimelineView(.periodic(from: Date(), by: 20)) { context in
                        Text(Self.wallClock(context.date))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .padding(
                        .leading,
                        settings.showNetworkSpeed
                            && !engine.networkSpeedText.isEmpty ? 4 : 10
                    )
                }
                // 定时停止（233 与小窗互换）：月亮挪到
                // 顶栏右胶囊原小窗位置，逻辑不变，仍
                // 打开 .sleep 二级面板
                sleepMenuView(height: 40) // 239
                Button {
                    showSettings = true
                    showControls()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 40, height: 40) // 240 设置钮44->40
                        .contentShape(Rectangle())
                }
            }
            .padding(.trailing, 2)
            .frame(height: 40) // 240 右胶囊高44->40
            .glassEffect(.clear, in: Capsule())
        }
        .padding(.horizontal, 14) // 240 顶栏收窄边距12->14
        .foregroundStyle(.white)
        .buttonStyle(PlayerPressButtonStyle())
    }

    private static func wallClock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    /// 横屏底部控件：进度行 + 整行工具栏（对齐 Flutter 横屏页）。
    /// 渐变罩与安全区边距已上移到 chrome 统一处理，这里只剩
    /// 控件本体（旧版自带 200pt 渐变 + 底 10pt 是与 chrome
    /// 重复且压 Home 指示条的根源之一）。
    /// 修复轮 19：整行收进一个玻璃胶囊，与竖屏同口径。
    private var bottomControls: some View {
        // 234 两层紧凑：第一层工具栏（选集/PiP 在两端内），
        // 第二层时间+细进度同行；不再单独时间行
        VStack(spacing: 0) {
            toolbar
            sliderRow
        }
        .padding(.horizontal, 6) // 240 底胶囊内边距收
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 14) // 240 底胶囊收窄边距10->14
    }

    /// 竖屏底部合并胶囊（修复轮 19）：旧版是控制块
    /// （圆角 20 玻璃）+ 下方独立集数条（胶囊玻璃）两条
    /// 分离的宽条堆在底部，笨重且一起溢出。现合并成
    /// 一个玻璃胶囊：控制行（上下集/播放/倍速/选集）
    /// + 进度行 + 时间行（进度条下方居中）+ 集数小字行（只放「第 X 集」小字
    /// 与小窗入口；剧名全名归顶栏标题胶囊，不再进底
    /// 部——用户 21:13 定）。233 起小窗在底部右下角、
    /// 定时停止月亮在顶栏右胶囊（两者互换，功能不变）
    private var portraitBottomCapsule: some View {
        // 两层紧凑：第一层上下集/暂停/分辨率/倍速/
        // 选集/全屏(最右)匀开，第二层时间+细进度同行；
        // 小窗已移画面右侧与左锁对称，不在底栏
        VStack(spacing: 0) {
            portraitToolbar
            sliderRow
        }
        .padding(.horizontal, 6) // 240 底胶囊内边距收
        .padding(.vertical, 1)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 14) // 240 底胶囊收窄边距10->14
        .foregroundStyle(.white)
        .buttonStyle(PlayerPressButtonStyle())
    }

    /// 底部胶囊里的集数小字（修复轮 19）：只出「第 X 集」，
    /// 不带剧名（剧名在顶栏标题胶囊）；无会话/无标签时不出
    private var currentEpisodeCaption: String? {
        guard let session,
              session.episodeLabels.indices.contains(session.index)
        else { return nil }
        return Self.episodeDisplayText(
            session.episodeLabels[session.index]
        )
    }

    /// 竖屏底栏（预览图定版）：上集/播放/下集、
    /// 分辨率、倍速、选集、全屏，匀开排满整行。
    /// 相对旧版：小窗已移画面右侧（见 chrome），
    /// 全屏占原小窗的最右位，选集占原全屏位，
    /// 分辨率与倍速互换且只显分辨率不带源名
    /// （portraitQualityLabel，实际画质优先）
    private var portraitToolbar: some View {
        HStack(spacing: 2) {
            if let session {
                Button {
                    Task { await switchEpisode(previous: true) }
                } label: {
                    Image(systemName: "backward.end.fill")
                        .frame(width: 32, height: 36)
                }
                .disabled(!session.canPrevious || switching)
                Spacer(minLength: 2)
            }
            Button {
                Haptics.tap()
                engine.togglePlayPause()
                showControls()
            } label: {
                Image(systemName: engine.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 23))
                    .frame(width: 36, height: 36)
            }
            if let session {
                Spacer(minLength: 2)
                Button {
                    Task { await switchEpisode(previous: false) }
                } label: {
                    Image(systemName: "forward.end.fill")
                        .frame(width: 32, height: 36)
                }
                .disabled(!session.canNext || switching)
            }
            if showsQualityEntry {
                Spacer(minLength: 2)
                Button {
                    openSecondaryPanel(.quality)
                } label: {
                    Text(portraitQualityLabel)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                        .frame(minWidth: 38, minHeight: 36)
                        .contentShape(Rectangle())
                }
            }
            Spacer(minLength: 2)
            Button {
                openSecondaryPanel(.speed)
            } label: {
                Text(speedLabel(currentSpeed))
                    .font(.footnote.weight(.bold))
                    .lineLimit(1)
                    .frame(minWidth: 38, minHeight: 36)
                    .contentShape(Rectangle())
            }
            // 选集占原全屏位（全屏已移最右）：
            // 有集数标签出图标+「第 X 集」，无标签
            // 但可切集只出图标，不可切只出小字，
            // 都没有则整项不出、其余照样匀开
            if currentEpisodeCaption != nil
                || session?.onSelectEpisode != nil
                || session?.onEpisodeWebFallback != nil {
                Spacer(minLength: 2)
                portraitEpisodeButton
            }
            Spacer(minLength: 2)
            Button {
                toggleFullscreen()
            } label: {
                Image(systemName: fullscreenIconName)
                    .frame(width: 32, height: 36)
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(PlayerPressButtonStyle())
    }

    /// 竖屏选集入口（原左端集数小字逻辑原样
    /// 搬到原全屏位，功能不变）
    @ViewBuilder
    private var portraitEpisodeButton: some View {
        if let caption = currentEpisodeCaption {
            if session?.onSelectEpisode != nil
                || session?.onEpisodeWebFallback != nil {
                Button {
                    showEpisodes = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "list.number")
                            .font(.caption2)
                        Text(caption)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
            } else {
                Text(caption)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .frame(height: 36)
            }
        } else if session?.onSelectEpisode != nil
            || session?.onEpisodeWebFallback != nil {
            Button {
                showEpisodes = true
            } label: {
                Image(systemName: "list.number")
                    .frame(width: 34, height: 36)
                    .contentShape(Rectangle())
            }
        }
    }

    /// 竖屏画面右侧小窗钮：与左锁同尺寸同玻璃
    /// 圆底、同高对称（预览图）；横屏不用它，
    /// 横屏小窗仍走底部 pipButton
    private var portraitSidePipButton: some View {
        Button {
            startPiP()
        } label: {
            Image(systemName: "pip.enter")
                .font(.subheadline)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
                .glassEffect(.clear.interactive(), in: Circle())
        }
        .buttonStyle(PlayerPressButtonStyle())
    }

    /// 小窗按钮（233）：横屏工具栏最右端用
    /// （竖屏已移画面右侧 portraitSidePipButton）；
    /// 常显常亮，点击由桥给成败 toast
    private func pipButton(height: CGFloat) -> some View {
        Button {
            startPiP()
        } label: {
            Image(systemName: "pip.enter")
                .frame(width: 34, height: height) // 240 小窗钮宽38->34
                .contentShape(Rectangle())
        }
    }

    /// 定时停止菜单（233 起在顶栏右胶囊，高度 44）

    private func sleepMenuView(height: CGFloat) -> some View {
        Button {
            openSecondaryPanel(.sleep)
        } label: {
            Image(systemName: sleepOption == .off ? "moon" : "moon.zzz.fill")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 40, height: max(height, 40)) // 240 月亮钮44->40
                .contentShape(Rectangle())
        }
    }

    /// 234 第二层：左当前时间、中间细进度、右总时长同行。
    /// 轨道 3pt：已播白、缓冲浅灰、未播半透灰；滑块 12pt
    /// 小圆点，拖动放大到 18pt 并出时间气泡，松手即 seek
    /// （钉住/预取/点按 seek 口径与 233 前一致）
    private var sliderRow: some View {
        HStack(spacing: 8) {
            Text(clockText(displayPosition))
                .font(.system(size: 10).monospacedDigit()) // 240 时间11->10
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .fixedSize()
            progressTrack
            Text(clockText(engine.duration))
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .fixedSize()
        }
        .frame(height: 28) // 240 进度行32->28
        .opacity(engine.duration <= 0 ? 0.35 : 1)
        .onChange(of: engine.currentTime) { _, now in
            if let target = scrubValue, abs(now - target) < 1.5 {
                scrubReleaseWork?.cancel()
                scrubValue = nil
                isScrubbingProgress = false
            }
        }
    }

    private var progressFraction: CGFloat {
        if engine.duration <= 0 { return 0 }
        let value = displayPosition / engine.duration
        return CGFloat(min(max(value, 0), 1))
    }

    private var bufferedFraction: CGFloat {
        if engine.duration <= 0 { return 0 }
        let value = engine.bufferedPosition / engine.duration
        return CGFloat(min(max(value, 0), 1))
    }

    private var progressTrack: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let playedWidth = width * progressFraction
            let bufferedWidth = width * bufferedFraction
            let thumbSize: CGFloat = isScrubbingProgress ? 16 : 10 // 240 滑块收
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.28))
                    .frame(height: 3)
                Capsule()
                    .fill(.white.opacity(0.5))
                    .frame(width: bufferedWidth, height: 3)
                Capsule()
                    .fill(.white)
                    .frame(width: playedWidth, height: 3)
                Circle()
                    .fill(.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .offset(x: playedWidth - thumbSize / 2)
                if isScrubbingProgress {
                    Text(clockText(displayPosition))
                        .font(.system(size: 12, weight: .semibold)
                            .monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.75), in: Capsule())
                        .fixedSize()
                        .offset(
                            x: min(max(playedWidth - 28, 0),
                                   max(width - 56, 0)),
                            y: -30
                        )
                }
            }
            .frame(width: width, height: 28)
            .contentShape(Rectangle())
            .onAppear { sliderTrackWidth = width }
            .onChange(of: width) { _, newWidth in
                sliderTrackWidth = newWidth
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard engine.duration > 0, width > 0
                        else { return }
                        if !isScrubbingProgress {
                            isScrubbingProgress = true
                            scrubReleaseWork?.cancel()
                            showControls()
                        }
                        let fraction = min(
                            max(value.location.x / width, 0), 1
                        )
                        let raw = Double(fraction) * engine.duration
                        let target = (raw * 4).rounded() / 4
                        if scrubValue == nil
                            || abs((scrubValue ?? 0) - target) >= 0.25 {
                            scrubValue = target
                            engine.prefetchSeekTarget(target)
                        }
                    }
                    .onEnded { value in
                        isScrubbingProgress = false
                        guard engine.duration > 0,
                              let target = scrubValue else {
                            showControls()
                            return
                        }
                        // 原地轻点滑块附近不重 seek（同旧口径）
                        let isTap = abs(value.translation.width) < 4
                        if isTap
                            && abs(target - engine.currentTime) < 1.5 {
                            scrubValue = nil
                isScrubbingProgress = false
                            showControls()
                            return
                        }
                        engine.seek(to: target)
                        scheduleScrubRelease()
                        showControls()
                    }
            )
        }
        .frame(height: 32)
    }

    /// 进度条钉住兜底释放（优化轮 ㉔）：松手 seek 后
    /// 2 秒引擎仍没落位（seek 超时由引擎侧处理），
    /// UI 不再无限钉住、滑块回到实际位置
    private func scheduleScrubRelease() {
        scrubReleaseWork?.cancel()
        let work = DispatchWorkItem { [self] in
            scrubValue = nil
        isScrubbingProgress = false
        }
        scrubReleaseWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 2, execute: work
        )
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            if let session {
                Button {
                    Task { await switchEpisode(previous: true) }
                } label: {
                    Image(systemName: "backward.end.fill")
                        .frame(width: 36, height: 36) // 240 横屏工具钮40->36
                }
                .disabled(!session.canPrevious || switching)
            }
            Button {
                Haptics.tap()
                engine.togglePlayPause()
                showControls()
            } label: {
                Image(systemName: engine.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 23))
                    .frame(width: 40, height: 36) // 240 横屏暂停钮收
            }
            if let session {
                Button {
                    Task { await switchEpisode(previous: false) }
                } label: {
                    Image(systemName: "forward.end.fill")
                        .frame(width: 36, height: 36)
                }
                .disabled(!session.canNext || switching)
            }
            Spacer()
            // 主控制 / 功能分组分隔（修复轮 20，条目 6）：
            // 左 = 上下集 / 播放，右 = 清晰度 / 倍速 /
            // 比例 / 选集 / 全屏 / 小窗，竖线一眼分开
            //（时间在进度条下方居中，233）
            Rectangle()
                .fill(.white.opacity(0.25))
                .frame(width: 1, height: 20)
                .padding(.horizontal, 2)
            // 清晰度常显（2.3.5）：单变体也显示当前画
            // 质；旧版 variants.count > 1 才显示，多数
            // 单变体视频控制栏上根本看不到画质调节
            if showsQualityEntry {
                Button {
                    openSecondaryPanel(.quality)
                } label: {
                    Text(qualityLabel)
                        .font(.footnote.weight(.medium))
                        .frame(minWidth: 36, minHeight: 36) // 240 横屏倍速/画质收
                        .contentShape(Rectangle())
                }
            }
            Button {
                openSecondaryPanel(.speed)
            } label: {
                Text(speedLabel(currentSpeed))
                    .font(.footnote.weight(.bold))
                    .frame(minWidth: 36, minHeight: 36) // 240 横屏倍速/画质收
                    .contentShape(Rectangle())
            }
            Button {
                openSecondaryPanel(.fit)
            } label: {
                Image(systemName: "aspectratio")
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            // 选集入口（181）：横屏旧版无选集钮，
            // 只能上下集一集集挪——与竖屏集数入口
            // 同口径出选集面板（含截流回网页会话）
            if session?.onSelectEpisode != nil
                || session?.onEpisodeWebFallback != nil {
                Button {
                    showEpisodes = true
                } label: {
                    Image(systemName: "list.number")
                        .frame(width: 36, height: 36)
                }
            }
            // 全屏按钮（优化轮 ⑲）：原选集列表按钮与
            // 竖屏胶囊的集数入口重复，换成全屏切换；
            // 横屏下选集走上下集按钮与滑动切集
            Button {
                toggleFullscreen()
            } label: {
                Image(systemName: fullscreenIconName)
                    .frame(width: 36, height: 36)
            }
            // 小窗按钮常显常亮（修复轮 13；233 起横屏
            // 亦在底部工具栏最右端，定时停止已挪顶栏；
            // 2.3.5 Q5 去半透明）；命中域宽度放大到
            // 44（修复轮 17）
            pipButton(height: 36) // 239
        }
        .foregroundStyle(.white)
        .buttonStyle(PlayerPressButtonStyle())
    }

    /// 当前实际画质请求（181）：门控改选/恢复换
    /// 变体后引擎 currentRequest 才是真值，页面
    /// activeRequest 可能还停在旧档
    private var qualityRequest: PlaybackRequest {
        engine.currentRequest ?? activeRequest
    }

    /// 清晰度入口是否显示（该显示都显示）：按引擎
    /// 实际请求判定——门控/恢复改选变体后页面
    /// activeRequest 可能还停在旧档（旧版入口随
    /// 页面请求显隐，改选后入口会消失或画质不对）；
    /// 单变体但计划声明了画质也显示当前档
    private var showsQualityEntry: Bool {
        let current = qualityRequest
        return !current.variants.isEmpty || current.quality > 0
    }

    private var qualityLabel: String {
        // build252：当前档显「线路名 · 1080P」
        // （quality-v 编码归一标准档），无线路名
        // 回落原画质档；quality=0 按当前地址匹配
        // 变体（181 口径不变），匹配不到显「自动」
        qualityRequest.currentQualityLabel
    }

    /// 实际画质档（标实际不标假）：按当前内核
    /// 已渲染的画面尺寸长边归一标准档——源声明
    /// 1080 但实际流只有 720 时以实际为准，不
    /// 拿声明冒充。尺寸未就绪（起播前）回 nil，
    /// 调用方才回落源声明。长边口径：横屏
    /// 1920x800（电影裁边）仍是 1080 档，竖屏
    /// 720x1280 是 720 档，都按长边对表
    private var actualQualityTier: Int? {
        let size = engine.activeKernel == .software
            ? engine.softwarePresentationSize
            : engine.presentationSize
        let longSide = max(size.width, size.height)
        guard longSide > 0 else { return nil }
        let table: [(side: CGFloat, tier: Int)] = [
            (640, 360), (854, 480), (960, 540),
            (1280, 720), (1920, 1080), (2560, 1440),
            (3840, 2160),
        ]
        // 按比例就近（对数距离），854 与 960
        // 这类相邻档不被绝对差带偏
        return table.min {
            abs(log(longSide / $0.side))
                < abs(log(longSide / $1.side))
        }?.tier
    }

    /// 竖屏底栏分辨率：只显分辨率不带源名/
    /// 线路名（预览图定版，横屏 qualityLabel
    /// 不变）。实际档已知就显实际档，源声明
    /// 与实际不符时不标假；实际未知才显声明
    /// 档，都没有显「自动」
    private var portraitQualityLabel: String {
        if let actual = actualQualityTier {
            return "\(actual)P"
        }
        let declared = qualityRequest.currentVariant?
            .displayQuality ?? qualityRequest.quality
        if declared > 0 {
            var probe = PlaybackVariant()
            probe.quality = declared
            return "\(probe.displayQuality)P"
        }
        return "自动"
    }

    /// 全屏按钮图标（优化轮 ⑲）：当前横屏出「退出
    /// 全屏」、竖屏出「进入全屏」
    private var fullscreenIconName: String {
        windowSize.width > windowSize.height
            ? "arrow.down.right.and.arrow.up.left"
            : "arrow.up.left.and.arrow.down.right"
    }

    /// 全屏切换（优化轮 ⑲）：iOS 16+ 用窗口场景的
    /// requestGeometryUpdate 请求方向——竖屏请求横
    /// 屏铺满、横屏请求回竖屏。系统拒绝（系统方向
    /// 锁定等）时把原因记进日记，不静默
    /// 播放方向设置消费（改动21）：横屏/竖屏时
    /// 入页请求对应方向，自动不干预；系统拒绝
    /// 只记日记不弹窗打扰起播
    private func applyPlaybackOrientation() {
        let mask: UIInterfaceOrientationMask
        switch settings.playbackOrientation {
        case "landscape": mask = .landscape
        case "portrait": mask = .portrait
        default: return
        }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: {
                $0.activationState == .foregroundActive
            })
            ?? UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first
        else { return }
        scene.requestGeometryUpdate(
            UIWindowScene.GeometryPreferences.iOS(
                interfaceOrientations: mask)
        ) { error in
            DiaryStore.shared.add(
                "播放方向请求未生效："
                    + error.localizedDescription)
        }
    }

    private func toggleFullscreen() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first
        else {
            showToast("全屏切换失败，请稍后再试")
            return
        }
        let toLandscape = windowSize.width <= windowSize.height
        let mask: UIInterfaceOrientationMask =
            toLandscape ? .landscape : .portrait
        scene.requestGeometryUpdate(
            UIWindowScene.GeometryPreferences.iOS(
                interfaceOrientations: mask
            )
        ) { error in
            DiaryStore.shared.add(
                "全屏切换未生效：\(error.localizedDescription)"
            )
            // 系统拒绝（方向锁定等）须告诉用户，旧版
            // 只记日记、点了没反应。回调线程不保证主
            // 线程，toast 切回主队列
            DispatchQueue.main.async {
                showToast("全屏切换失败，请检查系统方向锁定")
            }
        }
        // 发起留痕（2.2.1 线 B）：errorHandler 只在系
        // 统拒绝时回调，旧版成功路径日记无行、全屏点
        // 了没反应无从定性——发起即记一行，与失败行
        // 成对：有发起无失败 = 已请求成功，问题在别处
        DiaryStore.shared.add(
            "全屏切换已发起（目标：\(toLandscape ? "横屏" : "竖屏")）"
        )
        showControls()
    }

    // MARK: 页内二级面板

    private var secondaryPanelBottomPadding: CGFloat {
        if windowSize.height > windowSize.width {
            return 122
        }
        return 90
    }

    private var secondaryPanelRowsMaxHeight: CGFloat {
        // 清晰度按源分组后一行三个，聚合 11 线
        // 一组就占大字行+4 行胶囊；高度放宽到
        // 竖屏 7 行/横屏 4 行，超出仍滚动，其余
        // 面板行高不变只是可视区变高
        if windowSize.height > windowSize.width {
            return 52 * 7
        }
        return 52 * 4
    }

    private func secondaryPanelTitle(
        _ panel: SecondaryPanel
    ) -> String {
        switch panel {
        case .speed: return "倍速"
        case .quality: return "清晰度"
        case .fit: return "画面比例"
        case .sleep: return "定时停止"
        }
    }

    /// 二级面板本体：遮罩全屏拦截点按（不漏给手势层），
    /// 面板贴底栏上方、不被底栏遮挡；每行 52pt 全宽
    private func secondaryPanelView(
        _ panel: SecondaryPanel
    ) -> some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { closeSecondaryPanel() }
            VStack(spacing: 0) {
                Text(secondaryPanelTitle(panel))
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 48)
                Divider()
                ScrollView {
                    VStack(spacing: 0) {
                        secondaryPanelRows(panel)
                    }
                }
                .frame(maxHeight: secondaryPanelRowsMaxHeight)
            }
            .frame(maxWidth: 380)
            .glassEffect(
                .regular,
                in: RoundedRectangle(cornerRadius: 24)
            )
            .padding(.horizontal, 16)
            .padding(.bottom, secondaryPanelBottomPadding)
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: .bottom
            )
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func secondaryPanelRows(
        _ panel: SecondaryPanel
    ) -> some View {
        switch panel {
        case .speed:
            ForEach(
                Array(Self.speedOptions.reversed()),
                id: \.self
            ) { speed in
                secondaryRow(
                    title: speedLabel(speed),
                    selected: speed == currentSpeed
                ) {
                    applySpeedChoice(speed)
                }
            }
        case .quality:
            qualityPanelRows
        case .fit:
            ForEach(VideoFitMode.allCases, id: \.self) { mode in
                secondaryRow(
                    title: mode.label,
                    selected: mode == fit
                ) {
                    fitOverride = mode
                }
            }
        case .sleep:
            secondaryRow(
                title: "关闭",
                selected: sleepOption == .off
            ) { applySleep(.off) }
            secondaryRow(
                title: "播完本集",
                selected: sleepOption == .episodeEnd
            ) { applySleep(.episodeEnd) }
            ForEach([15, 30, 60, 90], id: \.self) { minutes in
                secondaryRow(
                    title: "\(minutes) 分钟",
                    selected: sleepOption == .minutes(minutes)
                ) { applySleep(.minutes(minutes)) }
            }
        }
    }

    /// 清晰度面板（定版）：按源分组，源名大字
    /// 第一行、画质胶囊一行三个；只出共用勾选
    /// 源里有这部剧的组（allQualityOptions 已
    /// 把关），没这剧的源不占位。选中只标实际
    /// 当前项一个
    private var qualityPanelRows: some View {
        let options = allQualityOptions(for: qualityRequest)
        let groups = qualityOptionGroups(options)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(groups) { group in
                if !group.sourceName.isEmpty {
                    Text(group.sourceName)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                        .frame(
                            maxWidth: .infinity,
                            alignment: .leading)
                        .padding(.top, 14)
                        .padding(.bottom, 8)
                }
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8),
                    ],
                    spacing: 8
                ) {
                    ForEach(group.options) { option in
                        qualityChip(option)
                    }
                }
                .padding(.bottom, 6)
            }
            if sharedVariantsLoading {
                Text("正在加载共用源画质…")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            if options.count == 1, !sharedVariantsLoading {
                Text("仅此一档")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    /// 画质胶囊：短字（不带源名）+ 实际当前项
    /// 对勾；点选立即切换并关面板（与旧行同）
    private func qualityChip(
        _ option: QualityDisplayOption
    ) -> some View {
        Button {
            switchQuality(option.variant)
            closeSecondaryPanel()
        } label: {
            HStack(spacing: 4) {
                if option.isCurrent {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                }
                Text(option.shortTitle)
                    .font(.subheadline.weight(
                        option.isCurrent
                            ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassEffect(
            option.isCurrent
                ? .regular.tint(.white.opacity(0.35))
                : .regular,
            in: Capsule())
    }

    /// 二级面板行：52pt 高、全宽 contentShape，
    /// 点选立即执行并关闭面板
    private func secondaryRow(
        title: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            closeSecondaryPanel()
        } label: {
            HStack(spacing: 12) {
                Text(title)
                    .font(.body.weight(
                        selected ? .semibold : .regular
                    ))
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

    private func lockButton(peekOnly: Bool) -> some View {
        Button {
            setLocked(!locked)
        } label: {
            Image(systemName: locked ? "lock.fill" : "lock.open")
                .contentTransition(
                    .symbolEffect(.replace))
                .font(.subheadline) // 240 锁钮44->40
                .frame(width: 40, height: 40)
                .contentShape(Circle())
                // 透明度看齐首页（修复轮 21，条目 4）：
                // 旧版 .glass 按钮样式是 .regular 量级，
                // 与顶/底栏同批改 .clear 玻璃圆底
                .glassEffect(.clear.interactive(), in: Circle())
        }
        .buttonStyle(PlayerPressButtonStyle())
    }

    // MARK: 定时停止 / 截图

    static let speedOptions: [Double] = [0.5, 0.75, 1.0, 1.1, 1.25, 1.5, 2.0, 3.0]

    /// 控件动效基线（优化轮 ㉒）：全页统一两条曲线
    /// ——显隐走 easeInOut 0.22（此前 chrome 显隐是
    /// 无动画硬切、与切集卡的动画并存就是「有的瞬
    /// 切有的慢动」）；面板/卡片位移走适中 spring
    /// （与切集卡弹回的既有手感同参）。按压反馈见
    /// PlayerPressButtonStyle
    static let controlsAnim: Animation = .easeInOut(duration: 0.22)
    static let panelAnim: Animation =
        .spring(response: 0.32, dampingFraction: 0.86)

    private var sleepSectionLabel: String {
        switch sleepOption {
        case .off:
            return "定时停止"
        case .episodeEnd:
            return "定时停止 · 本集播完后暂停"
        case .minutes:
            if let deadline = sleepDeadline {
                let formatter = DateFormatter()
                formatter.dateFormat = "HH:mm"
                return "定时停止 · \(formatter.string(from: deadline)) 暂停"
            }
            return "定时停止"
        }
    }

    @State private var sleepTask: Task<Void, Never>?

    /// 定时停止的当前选择（给设置面板打勾用）：off / episode / minutes:N
    private var sleepSelection: String {
        switch sleepOption {
        case .off: return "off"
        case .episodeEnd: return "episode"
        case .minutes(let minutes): return "minutes:\(minutes)"
        }
    }

    private func applySleepSelection(_ raw: String) {
        switch raw {
        case "off":
            applySleep(.off)
        case "episode":
            applySleep(.episodeEnd)
        default:
            if raw.hasPrefix("minutes:"),
               let minutes = Int(raw.dropFirst("minutes:".count)) {
                applySleep(.minutes(minutes))
            }
        }
    }

    /// 定时关闭默认时长落地（改动13）：读设置页
    /// 「定时关闭」的默认选择作初始值，分钟档
    /// 立即启动计时、播完本集走既有集末暂停；
    /// 只应用一次，播放器内临时改动不被回页覆盖
    private func applyDefaultSleepIfNeeded() {
        guard !sleepDefaultApplied else { return }
        sleepDefaultApplied = true
        let raw = UserDefaults.standard.string(
            forKey: "lvguo.sleepTimer.defaultOption") ?? "off"
        switch raw {
        case "episodeEnd":
            applySleep(.episodeEnd, revealControls: false)
        default:
            if let minutes = Int(raw),
               [15, 30, 60, 90].contains(minutes) {
                applySleep(
                    .minutes(minutes), revealControls: false)
            }
        }
    }

    private func applySleep(
        _ option: SleepOption, revealControls: Bool = true
    ) {
        sleepOption = option
        if revealControls { showControls() }
        sleepTask?.cancel()
        sleepDeadline = nil
        if case .minutes(let minutes) = option {
            sleepDeadline = Date().addingTimeInterval(Double(minutes) * 60)
            sleepTask = Task {
                try? await Task.sleep(
                    nanoseconds: UInt64(minutes) * 60 * 1_000_000_000
                )
                if !Task.isCancelled {
                    engine.pause()
                    sleepOption = .off
                    sleepDeadline = nil
                    showToast("定时停止，已暂停播放")
                }
            }
        }
    }

    private func takeScreenshot() async {
        showSettings = false
        do {
            let path = try await engine.captureScreenshot()
            showToast("已保存：\(path)")
        } catch {
            showToast("截图失败")
        }
    }
}

/// 播放页按钮按压反馈（优化轮 ㉒）：.plain 样式没
/// 有任何按压反馈，点按看起来像没生效（与 ㉓ 的
/// 「点了没反应」观感互相叠加）。按下缩 0.9 + 淡
/// 0.75、松手回弹，时长压在显隐基线之内
private struct PlayerPressButtonStyle: ButtonStyle {
    // disabled 外观（上下集到头/切集中）：旧版样式
    // 不读 isEnabled，禁用钮与可用钮一模一样、点了
    // 没反应像假活。禁用降到 0.35 透明且不做按压
    // 缩放，一眼可辨不可点
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(
                isEnabled && configuration.isPressed ? 0.9 : 1
            )
            .opacity(
                isEnabled
                    ? (configuration.isPressed ? 0.75 : 1)
                    : 0.35
            )
            .animation(
                .easeInOut(duration: 0.15),
                value: configuration.isPressed
            )
    }
}

/// 清晰度展示项（优化轮 ⑳）：同画质多线路变体在
/// 旧列表里是多行一模一样的「720P」——ForEach 以
/// quality 为 id、重复 id 行为未定义；点按又被
/// switchQuality 的 quality 判重挡住，两个 720P
/// 点谁都一样。这里按画质分组：单线路沿用原标
/// 签，多线路标「720P · 线路N」区分；isCurrent 按
/// 变体本体（url / 列表文本）判定，不只看画质。
/// title 为全名（源名 · 画质，toast 用），
/// shortTitle 为组内胶囊字（不带源名，源名由
/// 分组大字行承担），sourceName 为分组键
struct QualityDisplayOption: Identifiable {
    let variant: PlaybackVariant
    let title: String
    let shortTitle: String
    let sourceName: String
    let isCurrent: Bool
    let id: String

    func markingCurrent(_ value: Bool) -> QualityDisplayOption {
        QualityDisplayOption(
            variant: variant, title: title,
            shortTitle: shortTitle, sourceName: sourceName,
            isCurrent: value, id: id)
    }
}

/// 清晰度按源分组：源名大字第一行、画质胶囊
/// 一行三个（二级面板与播放设置共用同一分
/// 组，顺序保持选项原序：本源组在前、共用
/// 源按勾选序）。空组不生成；多组时无名组
/// 标「当前源」与共用源组对齐，单组无名不
/// 出假源名行（调用方据 sourceName 是否空
/// 决定出不出大字行）
struct QualityOptionGroup: Identifiable {
    let id: String
    let sourceName: String
    let options: [QualityDisplayOption]
}

func qualityOptionGroups(
    _ options: [QualityDisplayOption]
) -> [QualityOptionGroup] {
    var groups: [QualityOptionGroup] = []
    for option in options {
        if let i = groups.firstIndex(where: {
            $0.sourceName == option.sourceName
        }) {
            groups[i] = QualityOptionGroup(
                id: groups[i].id,
                sourceName: groups[i].sourceName,
                options: groups[i].options + [option])
        } else {
            groups.append(QualityOptionGroup(
                id: "group#\(groups.count)#\(option.sourceName)",
                sourceName: option.sourceName,
                options: [option]))
        }
    }
    let named = groups.filter { !$0.options.isEmpty }
    guard named.count > 1 else { return named }
    return named.map { group in
        group.sourceName.isEmpty
            ? QualityOptionGroup(
                id: group.id, sourceName: "当前源",
                options: group.options)
            : group
    }
}

/// 选中标记只标实际一个：同址多档、跨源同址
/// 时旧版会同时标多个「当前」，是假标。候选
/// 多个时优先来源与当前请求一致的那项，其
/// 余全部取消；没有候选就不标，不硬凑
func qualityOptionsMarkingSingleCurrent(
    _ options: [QualityDisplayOption],
    requestSourceId: String
) -> [QualityDisplayOption] {
    let candidates = options.indices.filter {
        options[$0].isCurrent
    }
    guard candidates.count > 1 else { return options }
    let chosen = candidates.first {
        !requestSourceId.isEmpty
            && options[$0].variant.sourceId
                == requestSourceId
    } ?? candidates[0]
    return options.enumerated().map { index, option in
        option.markingCurrent(index == chosen)
    }
}

/// 组装展示项并落实「实际画质不标假」：当前
/// 项已知实际档时，胶囊字里的声明档换成实
/// 际档（源声明 1080、实际 720 就显 720P）；
/// 胶囊字本无档位（聚合线路名）则补实际档。
/// 非当前项没播过无从核实，保持源声明
func makeQualityDisplayOption(
    variant: PlaybackVariant,
    shortTitle: String,
    sourceName: String,
    isCurrent: Bool,
    actualTier: Int?,
    id: String
) -> QualityDisplayOption {
    var chip = shortTitle
    if isCurrent, let actualTier, actualTier > 0 {
        let declared = variant.displayQuality
        if declared > 0, declared != actualTier,
           chip.contains("\(declared)P") {
            chip = chip.replacingOccurrences(
                of: "\(declared)P", with: "\(actualTier)P")
        } else if declared == 0
            || !chip.contains("\(declared)P") {
            if chip == "默认" || chip == "自动" {
                chip = "\(actualTier)P"
            } else if !chip.contains("\(actualTier)P") {
                chip = "\(chip) · \(actualTier)P"
            }
        }
    }
    return QualityDisplayOption(
        variant: variant,
        title: sourceName.isEmpty
            ? chip : "\(sourceName) · \(chip)",
        shortTitle: chip,
        sourceName: sourceName,
        isCurrent: isCurrent,
        id: id)
}

/// 聚合源（cmsagg）线路展开：源当前只回一条
/// variant、其余线路全塞进 backupUrls 且不带
/// 线路名（源侧问题，见交付说明），宿主旧版
/// 只露一条、其余只能等失败恢复时被动切。
/// 这里把 backupUrls 展开成可选线路全显示：
/// 主线用源给的线路名（如意资源等），展开线
/// 无名只能标线路N。聚合源 quality 是写死
/// 1080 的假声明，展开副本一律归 0（未知），
/// 胶囊只显线路名，当前线再补实际档，不标
/// 假 1080P。源日后回 11 条带名 variant 时
/// 本展开自动让位：backup 与已有 variant 同
/// 址的全部去重，不重复出线。非聚合源原样
/// 返回（同档双 CDN 备用不进菜单，旧口径）
func expandedAggregateLineVariants(
    _ variants: [PlaybackVariant]
) -> [PlaybackVariant] {
    let isAggregate = variants.contains {
        $0.siteId == "cmsagg" || $0.sourceId == "cmsagg"
    }
    guard isAggregate else { return variants }
    var knownUrls = Set(
        variants.compactMap { $0.url?.absoluteString })
    var result: [PlaybackVariant] = []
    for variant in variants {
        var main = variant
        main.quality = 0
        result.append(main)
        for backup in variant.backupUrls {
            let key = backup.absoluteString
            guard !knownUrls.contains(key),
                  result.count < 16 else { continue }
            knownUrls.insert(key)
            var line = variant
            line.url = backup
            line.quality = 0
            line.lineName = "线路\(result.count + 1)"
            line.playlistText = nil
            // 展开线的备用 = 其余全部线路（含主
            // 线），切过去后失败仍有线可退
            var others: [URL] = []
            if let mainUrl = variant.url {
                others.append(mainUrl)
            }
            others.append(contentsOf: variant.backupUrls
                .filter { $0 != backup })
            line.backupUrls = others
            result.append(line)
        }
    }
    return result
}

/// 按请求构造清晰度展示项：画质降序（与旧列表同
/// 序），当前变体按本体匹配标出且只标一个
func qualityDisplayOptions(
    for request: PlaybackRequest,
    actualTier: Int? = nil
) -> [QualityDisplayOption] {
    // variants 空但计划声明了画质（入口按
    // quality > 0 显示）：面板至少出当前档
    // 一行，不许点开是空面板。当前档按请求
    // 本体合成，选中态为真，点按判重跳过；
    // 聚合源合成档同样展开 backupUrls 全线
    if request.variants.isEmpty, request.quality > 0 {
        var current = PlaybackVariant()
        current.quality = request.quality
        current.url = request.url
        current.backupUrls = request.backupUrls
        current.playlistText = request.playlistText
        current.headers = request.headers
        current.lineName = request.lineName
        current.siteId = request.siteId
        current.decryptionKeyHex = request.decryptionKeyHex
        current.sourceId = request.sourceId
        let expanded = expandedAggregateLineVariants(
            [current])
        let options = expanded.enumerated().map {
            index, variant in
            makeQualityDisplayOption(
                variant: variant,
                shortTitle: variant.quality > 0
                    ? "\(variant.displayQuality)P" : "默认",
                sourceName: variant.sourceName,
                isCurrent: variant.url == request.url
                    && variant.playlistText
                        == request.playlistText,
                actualTier: actualTier,
                id: "current#\(request.quality)#\(index)")
        }
        return qualityOptionsMarkingSingleCurrent(
            options, requestSourceId: request.sourceId)
    }
    let variants = expandedAggregateLineVariants(
        request.variants)
    // 线路编码源（build255 网飞猫 siteId）：
    // 菜单按 variants 源序（健康排行，极速蓝光
    // /超清2/蓝光10/大陆专用/HN/IK 实际名），
    // 不按 quality 编码重排；普通源画质降序
    let lineCoded = variants.contains {
        !$0.siteId.isEmpty
    }
    let sorted = lineCoded
        ? variants
        : variants.sorted {
            $0.quality > $1.quality
        }
    // build252：按归一标准档分组（网飞猫
    // 1080/1079/1078 同为 1080 档多线，旧版按
    // 原始 quality 分组永不触发线路标注，菜单
    // 只剩 1080P/1079P 看不出哪条线）。有线路名
    // 靠名字区分（超清2 · 1080P），无名才标
    // 线路N（N 为该档内序号）；标题仍重名
    // （同名同档两条）同样补线路N 消歧
    let options = sorted.enumerated().map { index, variant in
        // 1.0.2 老板定：选项默认只显示画质
        // （如 1080P），不显示线路名/线路N；
        // 同档多线胶囊同字，选中对勾区分当前
        let shortTitle = variant.quality > 0
            ? "\(variant.displayQuality)P" : "默认"
        // 当前变体按本体匹配：切备用线路认领新
        // 变体后 quality 随之换，但旧请求 quality
        // 可能还停在旧档，地址本体才是真值
        let isCurrent = variant.url == request.url
            && variant.playlistText == request.playlistText
            && (variant.url != nil
                || variant.quality == request.quality)
        let rawKey = variant.url?.absoluteString
            ?? variant.playlistText ?? ""
        return makeQualityDisplayOption(
            variant: variant,
            shortTitle: shortTitle,
            sourceName: variant.sourceName,
            isCurrent: isCurrent,
            actualTier: actualTier,
            id: "\(rawKey)#\(index)")
    }
    return qualityOptionsMarkingSingleCurrent(
        options, requestSourceId: request.sourceId)
}

// MARK: - 播放设置面板

/// 播放设置：条目与顺序对齐 Flutter playback_sheets.dart
/// （倍速/清晰度/画面比例/画面调节/A-B 循环/截图/字幕/音轨/
/// 定时停止/小窗/锁定）。控件用系统 List 与开关/滑杆。
/// 字幕延迟不摆假滑杆：AVPlayer 没有字幕延迟接口，面板里
/// 只给一行说明（见 README 对齐表）。
struct PlaybackSettingsSheet: View {
    @ObservedObject var engine: PlaybackEngine
    /// 本集弹幕数据（无数据时开关旁明示，不假活）
    @ObservedObject var danmakuController: DanmakuController
    /// 清晰度展示项（优化轮 ⑳）：调用方按当前请求
    /// 算好（同画质多线路已分组标注、选中态按本体）
    let qualityOptions: [QualityDisplayOption]
    let currentSpeed: Double
    let fit: VideoFitMode
    @Binding var eqBrightness: Int
    @Binding var eqContrast: Int
    @Binding var eqSaturation: Int
    let sleepLabel: String
    let sleepSelection: String
    let onSpeed: (Double) -> Void
    let onQuality: (PlaybackVariant) -> Void
    let onFit: (VideoFitMode) -> Void
    let onScreenshot: () async -> Void
    let onSleep: (String) -> Void
    let onPiP: () -> Void
    let onLock: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var danmakuPreferences: DanmakuPreferencesStore
    @State private var showDanmakuSettings = false

    var body: some View {
        NavigationStack {
            List {
                Section("倍速") {
                    chipGrid {
                        ForEach(
                            PlayerPage.speedOptions, id: \.self
                        ) { speed in
                            chipButton(
                                title: speedLabel(speed),
                                selected: speed == currentSpeed
                            ) {
                                onSpeed(speed)
                            }
                        }
                    }
                }
                // 清晰度常显（2.3.5）：单变体也显示当前画
                // 质；旧版 qualityOptions.count > 1 才显
                // 示，多数单变体视频面板里没有清晰度区
                if !qualityOptions.isEmpty {
                    Section("清晰度") {
                        // 与清晰度面板同口径：按源分组、
                        // 源名大字第一行、画质一行三个，
                        // 胶囊只显短字不带源名
                        ForEach(
                            qualityOptionGroups(qualityOptions)
                        ) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                if !group.sourceName.isEmpty {
                                    Text(group.sourceName)
                                        .font(.title3.weight(.semibold))
                                        .lineLimit(1)
                                }
                                LazyVGrid(
                                    columns: [
                                        GridItem(.flexible(), spacing: 8),
                                        GridItem(.flexible(), spacing: 8),
                                        GridItem(.flexible(), spacing: 8),
                                    ],
                                    spacing: 8
                                ) {
                                    ForEach(group.options) { option in
                                        chipButton(
                                            title: option.shortTitle,
                                            selected: option.isCurrent
                                        ) {
                                            onQuality(option.variant)
                                        }
                                    }
                                }
                            }
                            .listRowInsets(EdgeInsets(
                                top: 8, leading: 16,
                                bottom: 8, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                        // 单变体注明仅此一档（2.3.5）
                        if qualityOptions.count == 1 {
                            Text("仅此一档")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section("画面比例") {
                    chipGrid {
                        ForEach(
                            VideoFitMode.allCases, id: \.self
                        ) { mode in
                            chipButton(
                                title: mode.label,
                                selected: mode == fit
                            ) {
                                onFit(mode)
                            }
                        }
                    }
                }
                Section("画面调节") {
                    eqSlider("亮度", value: $eqBrightness)
                    eqSlider("对比度", value: $eqContrast)
                    eqSlider("饱和度", value: $eqSaturation)
                }
                Section("A-B 循环") {
                    HStack {
                        Button(engine.abA == nil
                            ? "设 A 点"
                            : "A \(clockText(engine.abA ?? 0))") {
                            engine.setPointA()
                        }
                        .frame(minWidth: 64, minHeight: 44)
                        .contentShape(Rectangle())
                        Spacer()
                        Button(engine.abB == nil
                            ? "设 B 点"
                            : "B \(clockText(engine.abB ?? 0))") {
                            engine.setPointB()
                        }
                        .frame(minWidth: 64, minHeight: 44)
                        .contentShape(Rectangle())
                        .disabled(engine.abA == nil)
                        // 未设 A 点时 B 点禁用须看得出来
                        // （本行走 .plain 样式、不经
                        // PlayerPressButtonStyle 的降透明）
                        .opacity(engine.abA == nil ? 0.35 : 1)
                        if engine.abA != nil || engine.abB != nil {
                            Spacer()
                            Button("清除", role: .destructive) {
                                engine.clearAB()
                            }
                            .frame(minWidth: 64, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                }
                Section("截图") {
                    Button {
                        Task { await onScreenshot() }
                    } label: {
                        Text("截图")
                            .frame(
                                maxWidth: .infinity,
                                minHeight: 44,
                                alignment: .leading
                            )
                            .contentShape(Rectangle())
                    }
                    Text("保存当前帧到应用文件")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // 字幕区双内核常显：旧版无轨道即整区消失
                // ——系统内核无 legible 组时不显、软件内
                // 核恒有「关闭」行显，两内核入口不一致，
                // 用户无从判断是没字幕还是功能缺失。无轨
                // 道时明示，单音轨同理（见下方音轨区）
                Section("字幕") {
                    if engine.subtitleOptions.isEmpty {
                        Text("无可用字幕")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(minHeight: 44)
                    } else {
                        ForEach(engine.subtitleOptions) { option in
                            checkRow(title: option.title, checked: option.selected) {
                                engine.selectSubtitle(id: option.id)
                            }
                        }
                        Text("字幕延迟暂不可用")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("弹幕") {
                    Toggle("显示弹幕", isOn: $danmakuPreferences.enabled)
                        .frame(minHeight: 44)
                    // 本集无弹幕数据时明示：旧版开关照常
                    // 可拨、画面毫无变化，像开关坏了。
                    // 开关本身保留可拨（它是跨集偏好，
                    // 下一集有数据即生效），只标注本集
                    // 状态；加载未完成与源未提供同口径
                    // 标注暂无，不误报「无弹幕」
                    if danmakuController.items.isEmpty {
                        Text(
                            danmakuController.loaded
                                ? "本集无弹幕"
                                : "本集暂无弹幕（未加载到数据）"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 44)
                    }
                    Button {
                        showDanmakuSettings = true
                    } label: {
                        Text("弹幕设置…")
                            .frame(
                                maxWidth: .infinity,
                                minHeight: 44,
                                alignment: .leading
                            )
                            .contentShape(Rectangle())
                    }
                    Text("本源有弹幕先用本源；没有时自动适配到自部署弹幕服务匹配（需在弹幕设置填 TOKEN），匹配不准不显示")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // 音轨区双内核常显（同字幕区）：旧版单音
                // 轨整区消失；现单轨也出选中行、无轨明示
                Section("音轨") {
                    if engine.audioOptions.isEmpty {
                        Text("无可用音轨")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(minHeight: 44)
                    } else {
                        ForEach(engine.audioOptions) { option in
                            checkRow(title: option.title, checked: option.selected) {
                                engine.selectAudioTrack(id: option.id)
                            }
                        }
                    }
                }
                Section(sleepLabel) {
                    checkRow(title: "关闭", checked: sleepSelection == "off") {
                        onSleep("off")
                    }
                    checkRow(title: "播完本集", checked: sleepSelection == "episode") {
                        onSleep("episode")
                    }
                    ForEach([15, 30, 60, 90], id: \.self) { minutes in
                        checkRow(
                            title: "\(minutes) 分钟",
                            checked: sleepSelection == "minutes:\(minutes)"
                        ) {
                            onSleep("minutes:\(minutes)")
                        }
                    }
                }
                Section {
                    // 常显可点（修复轮 13，同播放页按钮；
                    // 2.3.5 Q5：possible 不可靠，不作任何
                    // 禁用/半透明条件），成败由桥反馈
                    Button {
                        dismiss()
                        // 等 sheet 收起动画走完再启动小窗：
                        // 旧版 dismiss 后立即 onPiP，呈现
                        // 转场未落定就起 PiP 易被系统吞掉、
                        // 点了没反应。0.5 秒覆盖收起动画
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 0.5
                        ) {
                            onPiP()
                        }
                    } label: {
                        Label("小窗播放", systemImage: "pip.enter")
                            .frame(
                                maxWidth: .infinity,
                                minHeight: 44,
                                alignment: .leading
                            )
                            .contentShape(Rectangle())
                    }
                    Button {
                        onLock()
                    } label: {
                        Label("锁定屏幕", systemImage: "lock")
                            .frame(
                                maxWidth: .infinity,
                                minHeight: 44,
                                alignment: .leading
                            )
                            .contentShape(Rectangle())
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("播放设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        // 弹窗加深实体（用户定）：不透明深底，
        // 不透视频画面
        .solidSheet()
        .sheet(isPresented: $showDanmakuSettings) {
            NavigationStack { DanmakuSettingsView() }
                .solidSheet()
                .onAppear { Haptics.tap() }
        }
        .onChange(of: eqBrightness) { _, _ in applyEQ() }
        .onChange(of: eqContrast) { _, _ in applyEQ() }
        .onChange(of: eqSaturation) { _, _ in applyEQ() }
    }

    private func applyEQ() {
        engine.setVideoEQ(
            brightness: eqBrightness, contrast: eqContrast, saturation: eqSaturation
        )
    }

    private func eqSlider(_ title: String, value: Binding<Int>) -> some View {
        HStack {
            Text(title)
            Slider(
                value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: { value.wrappedValue = Int($0.rounded()) }
                ),
                in: -100...100, step: 1
            )
            Text("\(value.wrappedValue)")
                .font(.callout.monospacedDigit())
                .frame(width: 40, alignment: .trailing)
        }
        .frame(minHeight: 44)
    }

    /// 选项胶囊组（优化轮 ⑳）：倍速/清晰度/画面比
    /// 例由整行列表改横排小胶囊——旧版 8 个倍速占
    /// 8 行、面板大半屏；自适应网格两行内排完，
    /// 面板高度随之收紧
    private func chipGrid<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        LazyVGrid(
            columns: [
                GridItem(.adaptive(minimum: 72), spacing: 8)
            ],
            alignment: .leading,
            spacing: 8,
            content: content
        )
        .listRowInsets(
            EdgeInsets(
                top: 8, leading: 16, bottom: 8, trailing: 16
            )
        )
        .listRowBackground(Color.clear)
    }

    private func chipButton(
        title: String, selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(
                    selected ? .semibold : .regular
                ))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassEffect(
            selected
                ? .regular.tint(
                    appearance.themeColor.seed.opacity(0.5)
                )
                : .regular,
            in: Capsule()
        )
    }

    private func checkRow(
        title: String, checked: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                if checked {
                    Image(systemName: "checkmark")
                        // 修复轮 27：选中对勾改跟随主题色
                        .foregroundStyle(appearance.themeColor.seed)
                        .fontWeight(.semibold)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 选集面板

struct EpisodeGridSheet: View {
    let labels: [String]
    let current: Int
    let onSelect: (Int) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 76), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(labels.indices, id: \.self) { index in
                        Button {
                            onSelect(index)
                            dismiss()
                        } label: {
                            Text(labels[index])
                                .font(.footnote.weight(
                                    index == current ? .semibold : .regular
                                ))
                                .lineLimit(1)
                                .frame(
                                    maxWidth: .infinity,
                                    minHeight: 48
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            index == current
                                ? .regular.tint(.white.opacity(0.35))
                                : .regular,
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                        .id(index)
                    }
                }
                .padding()
            }
            // 打开即定位当前集（181）：旧版恒停在
            // 第 1 集，长剧选集要自己滚半天
            .onAppear {
                if labels.indices.contains(current) {
                    proxy.scrollTo(current, anchor: .center)
                }
            }
            }
            .navigationTitle("选集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        // 弹窗加深实体（用户定）：同播放设置面板
        .solidSheet()
    }
}
