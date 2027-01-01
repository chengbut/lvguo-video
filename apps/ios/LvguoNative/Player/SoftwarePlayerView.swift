import AVFoundation
import AVKit
import CoreMedia
import KSPlayer
import SwiftUI
import UIKit

// MARK: - 软件内核画中画桥（修复轮 11）

/// 软件内核小窗桥：KSMEPlayer 自带一个基于
/// AVSampleBufferDisplayLayer 的 PiP 控制器
/// （KSPictureInPictureController，AVPictureInPictureController
/// 子类，内容源是 MetalPlayView 的 displayLayer——内核
/// 在 options.isUseDisplayLayer 成立时逐帧把解码帧
/// enqueue 进该层）。本桥只做三件事：接管该控制器的
/// delegate（不用 KSPlayerLayer 的 pipStart——它会把
/// delegate 抢成 layer 自己且其恢复回调不调
/// completionHandler，与本页 fullScreenCover 形态冲突）、
/// 观察 isPictureInPicturePossible、转发开始/停止/失败。
/// 帧供给的前提是内核走 displayLayer 渲染通路；若真机
/// 上 displayLayer 没帧，系统会报 failedToStart，本桥
/// 如实记日记并回调页面 toast，不假装成功。
///
/// 控制器会被内核中途整只替换（修复轮 12，KSPlayer
/// 2.3.4 源码实证）：MetalPlayView 在格式描述变化时
/// 换掉 displayView，KSMEPlayer 的 DisplayLayerDelegate
/// .change 随即把 _pipController 换成一只全新的
/// KSPictureInPictureController。修复轮 11 的桥只在
/// attach 与 readyToPlay 抓一次、且弱持有——旧控制器
/// 被替换后桥指向失效（弱引用变 nil），新控制器没人
/// 接 delegate、没人观察 isPossible、自动启动标志也
/// 丢在旧控制器上，真机表现为小窗按钮不出现/点了
/// 没反应。改法：桥不认死一只控制器——coordinator
/// 注入 controllerProvider 现取现用，并在每次内核
/// 状态/进度回调里调 refreshController() 核对身份，
/// 变了就重新接管（delegate + KVO + 自动启动标志）。
///
/// 修复轮 13（1.6 真机：播放页没有小窗按钮、切后台不
/// 自动进小窗）：轮 12 的接管救不回 possible——桥接管
/// 的那只内核控制器是在 makeUIView 阶段首访懒建的，
/// 绑的是尚未入窗的 displayLayer；此后桥只做身份核
/// 对、从不重建，而同一内核跨集复用同一 videoOutput，
/// 这只「出生太早」的控制器就是整场唯一一只，
/// possible 终生为 false（按钮以它为显隐条件、自动
/// 兜底也以它为门槛，两个症状同源）。改法：桥不再借
/// 内核的控制器，改为在渲染视图已上屏后用内核当前
/// displayLayer 自建一只 AVPictureInPictureController
/// （回放委托经转发代理回到 KSMEPlayer 本体），图层
/// 被换就按新图层重建；possible 的每次变化、自建
/// 时刻的图层状态、系统第一次回放状态查询都进日记，
/// 下一轮真机能一锤定音。
/// 小窗回放委托的转发代理（修复轮 13）：系统靠
/// AVPictureInPictureSampleBufferPlaybackDelegate
/// 的查询（时间轴、是否暂停）完成对 sampleBuffer
/// 型小窗的可用性评估。KSMEPlayer 本体已实现这些
/// 方法（均为 public），代理只转发，并记下系统第
/// 一次来查询的时刻——这是「系统确实在评估这只
/// 控制器」的一手证据；内核已拆除时返回安全缺省
/// （无限时间轴 + 已暂停），不假造播放状态
/// 修复轮 21 复核（条目 0(a)）：播放代理自轮 13 起
/// 就已提供（ContentSource 建源时即传入本代理），
/// 「缺代理」嫌疑排除；本轮把系统问到的两个关键答
/// 案（timeRange / isPlaybackPaused）各落首条取证，
/// 并给 timeRange 加时长兜底——内核答案时长无效/
/// 为零而总长已知时桥替答，避免系统据此判不可用
/// 修复轮 22（2.0.5 真机日记证据全绿、possible 仍
/// 恒假）：卡点定性为内核喂其采样层的帧时间线——
/// KSPlayer 2.3.4 源码实证，内核入队时 PTS 写
/// .zero、duration 写 .invalid 且每帧带
/// DisplayImmediately，系统建不起播放时间线，借层
/// 路线原理上无解。桥改绑 App 自有采样层（见
/// SoftwarePiPFrameTap）：帧由旁路按播放器时钟打
/// 正确时间戳入队，控制器绑层身份随之恒定，格式
/// 标记改从旁路的格式描述取；层 failed 的 flush
/// 自愈也随层主权移交旁路，桥只报状态不再代冲
/// 修复轮 23（2.0.6 真机：自有层全绿、possible 仍
/// 恒假）：本轮以取证为主——事件代理其实自轮 13
/// 起已接（created.delegate = self，willStart/
/// didStart/didStop/failedToStart/restore 都在），
/// 真正缺的是 willStop 未实现、failedToStart 没记
/// underlying error 链、restore 没落日记，本轮补
/// 齐；点小窗的最后一条 possible 门控（控制器刚
/// 重建时只登记待启动）拆掉，登记之外立即调一次
/// 系统启动逼系统表态；启动时刻起每秒一行对齐快
/// 照（时间基时刻 vs 末帧 PTS）；控制器创建时记
/// 运行时 UIBackgroundModes 与代理被查状态
final class SoftwarePiPPlaybackDelegateProxy:
    NSObject, AVPictureInPictureSampleBufferPlaybackDelegate {
    weak var player: KSMEPlayer?
    /// 帧旁路（修复轮 35）：桥在 refreshController 里
    /// 与 player 一并注入，setPlaying 转发后直接让旁
    /// 路即时锚定时间基速率（见 tap.applyPiPPlayState）
    weak var tap: SoftwarePiPFrameTap?
    /// 小窗控件播放/暂停通知桥：托管续播看守凭此
    /// 区分用户主动暂停（不顶）与离场被系统暂停
    var onSetPlaying: ((Bool) -> Void)?
    private var queryLogged = false
    /// 查询结果落盘去重（修复轮 21）：系统问什么、桥
    /// 答什么各落首条——2.0.4 日记只证明系统来问过，
    /// 没留下桥的答案，possible 恒假时无从判断是不是
    /// 答案本身不合用（如 timeRange 时长为 0/无效，
    /// 系统会直接判不可用）
    private var timeRangeLogged = false
    private var pausedLogged = false
    /// 最近一次见到的有限总长（2.2.21，B2）：内核
    /// 在重开/失败窗口里会报无限时长，点播流绝不
    /// 能把无限原样递给系统（系统见无限即判直播）
    /// ——记下最近的有限总长作替答；从未见过有限
    /// 值时才回无限（真直播或从未装载）
    private var lastFiniteDuration: TimeInterval?

    private func noteQueryIfNeeded() {
        guard !queryLogged else { return }
        queryLogged = true
        DiaryStore.shared.add("小窗系统已开始查询回放状态（控制器进入评估）")
    }

    /// 系统是否已来查询过回放状态（修复轮 23）：桥
    /// 在控制器创建时把这一状态一并落盘，与「首查
    /// 时」的既有日志互为对照
    var hasBeenQueried: Bool { queryLogged }

    private static func timeText(_ time: CMTime) -> String {
        if !time.isValid { return "无效" }
        if time.isIndefinite { return "无限" }
        return String(format: "%.1f 秒", time.seconds)
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        noteQueryIfNeeded()
        onSetPlaying?(playing)
        player?.pictureInPictureController(
            pictureInPictureController, setPlaying: playing)
        // 点按即时锚定（修复轮 35）：转发给内核之后，
        // 让帧旁路立刻把时间基速率对齐到新状态，不等
        // 帧节拍的防抖窗口（暂停后帧流停摆，等不到）
        tap?.applyPiPPlayState(playing)
    }

    func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        noteQueryIfNeeded()
        // 2.2.21（B2）：无限区间只留给真直播/从未
        // 装载——点播流已知总长时绝不回无限，否则
        // 系统把小窗当直播流（#76/#77：失败页后小
        // 窗挂「直播」角标、中央变停止钮）。内核在
        // 重开换址窗口与终局失败后都会报无限时长，
        // 先取内核总长、再取最近总长，都没有才回无限
        guard let player else {
            if let cached = lastFiniteDuration, cached > 0 {
                return CMTimeRange(
                    start: .zero,
                    duration: CMTime(
                        seconds: cached, preferredTimescale: 600
                    )
                )
            }
            return CMTimeRange(
                start: .negativeInfinity, duration: .positiveInfinity)
        }
        let forwarded = player
            .pictureInPictureControllerTimeRangeForPlayback(
                pictureInPictureController)
        let duration = forwarded.duration
        // 有限正值（且有限大——正无限不是有限）：
        // 原样转发并记为最近总长
        if duration.isValid, !duration.isIndefinite,
           duration.seconds.isFinite, duration.seconds > 0 {
            lastFiniteDuration = duration.seconds
            if !timeRangeLogged {
                timeRangeLogged = true
                DiaryStore.shared.add(
                    "小窗回放查询：timeRange 起点"
                        + "\(Self.timeText(forwarded.start)) 时长"
                        + "\(Self.timeText(duration))（内核原样）"
                )
            }
            return forwarded
        }
        // 无效/零/无限：先取内核总长，再取最近总
        // 长；都没有才回无限（真直播或从未装载）
        let fallback = player.duration.isFinite
            && player.duration > 0
            ? player.duration : lastFiniteDuration
        if let fallback, fallback.isFinite, fallback > 0 {
            lastFiniteDuration = fallback
            if !timeRangeLogged {
                timeRangeLogged = true
                DiaryStore.shared.add(
                    "小窗回放查询：内核 timeRange 时长"
                        + "\(Self.timeText(duration)) 不可用，"
                        + "桥以总长 \(safeSecondsInt(fallback)) 秒替答"
                )
            }
            return CMTimeRange(
                start: .zero,
                duration: CMTime(
                    seconds: fallback,
                    preferredTimescale: 600
                )
            )
        }
        if !timeRangeLogged {
            timeRangeLogged = true
            DiaryStore.shared.add(
                "小窗回放查询：内核 timeRange 时长"
                    + "\(Self.timeText(duration)) 不可用且无已知总长，仍回无限区间"
            )
        }
        return forwarded
    }

    func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        noteQueryIfNeeded()
        guard let player else { return true }
        let paused = player.pictureInPictureControllerIsPlaybackPaused(
            pictureInPictureController)
        if !pausedLogged {
            pausedLogged = true
            DiaryStore.shared.add(
                "小窗回放查询：isPlaybackPaused → \(paused)"
            )
        }
        return paused
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        player?.pictureInPictureController(
            pictureInPictureController,
            didTransitionToRenderSize: newRenderSize)
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime
    ) async {
        guard let player else { return }
        await player.pictureInPictureController(
            pictureInPictureController, skipByInterval: skipInterval)
    }

    func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        player?
            .pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(
                pictureInPictureController) ?? false
    }
}

final class SoftwarePiPBridge: NSObject, ObservableObject,
    AVPictureInPictureControllerDelegate {
    @Published var isPossible = false
    @Published var isActive = false
    /// 点小窗窗口回 App 标记（2.3.0，症状 2）：系统在
    /// 停止小窗前先调 restore 代理，用户点窗口回 App
    /// 与点 X 关闭走同一条 didStop——托管方凭此区分：
    /// 回 App 时保持播放意图交前台接管，关闭时暂停释
    /// 放。start() 时复位、托管方消费后复位
    var restoreRequested = false
    /// 用户在小窗控件里主动暂停：托管续播看守不顶
    /// 用户暂停，只修返回页面时被系统暂停的那种
    private(set) var pipUserPaused = false
    var onStopped: (() -> Void)?
    /// 小窗内用户播停（181）：协调器注入同步引擎
    /// 意图，防自暂停自愈/托管看守顶掉用户暂停
    var onUserPlayStateChanged: ((Bool) -> Void)?
    /// 小窗活动状态变化（优化轮 ⑦）：coordinator 借
    /// 它通知引擎暂停/恢复卡死判定并重置恢复基线
    var onActivityChanged: ((Bool) -> Void)?
    var onFailed: ((String) -> Void)?
    /// coordinator 注册的延迟拆除（小窗中退出页面时
    /// teardown 先挂起，小窗关闭后由托管方调用）
    var deferredTeardownHandler: (() -> Void)?
    /// 延迟拆除期间对 coordinator 的强持有（修复轮 15，
    /// 返回闪退候选 1）：旧版 handler 弱捕获 coordinator，
    /// 而它没有任何强持有者——SwiftUI 在 dismantle 后
    /// 即释放它，handler 里的 self 已 nil，teardownNow
    /// 永远落空、KSPlayerLayer 走 deinit 裸释放 FFmpeg。
    /// 现由桥（被 PlaybackKeepAlive 强持有）续命到
    /// runDeferredTeardown 执行完再放开
    var deferredTeardownOwner: AnyObject?
    /// 小窗源的现取现用来源（coordinator 注入）：返回
    /// App 自有采样层（修复轮 22 起，不再借内核
    /// displayLayer）、帧旁路与内核本体；容器未入窗
    /// 时返回 nil——控制器只在图层入窗后才自建
    /// （修复轮 13，见类头注释）。修复轮 18：就绪判据
    /// 从「内核渲染视图 kernelIsPresented」改为「本
    /// App 容器入窗」——旧判据在真机健康播放时仍报
    /// 未上屏（2.0.1 日记），拿它当门槛会让源在关键
    /// 时刻取不到、桥守着旧图层控制器不重建
    var sourceProvider:
        (() -> (layer: AVSampleBufferDisplayLayer, player: KSMEPlayer,
                tap: SoftwarePiPFrameTap)?)?
    /// 采样层健康行去重（修复轮 18）：refreshController
    /// 被进度回调以约 10 次/秒驱动，健康行只在内容
    /// 变化时落一条；源缺失告警同样只在进入缺失态时
    /// 落一条，避免刷爆日记环
    private var lastHealthLine = ""
    private var sourceMissingLogged = false
    /// 控制器建成时绑定层的格式描述标记（修复轮 20）：
    /// 控制器若赶在层拿到格式描述之前建成，系统对它的
    /// possible 评估可能终生不翻真（2.0.2 日记定性：
    /// 层 rendering、帧带 CVPixelBuffer、possible 恒
    /// 假）——refresh 时对照此标记决定是否按现层重建
    private var builtFormatToken: String?
    private var formatWaitLogged = false
    /// 切后台自动进小窗（修复轮 12）：由播放页按
    /// 「自动画中画」设置同步到桥自建的控制器；按新
    /// 图层重建控制器时在 buildController 里补上，
    /// 状态回调里再调 refreshAutoStart() 复核
    var autoStartEnabled = false {
        didSet {
            // 227 崩溃修：后台赋值捕获新值投主队
            // 列，不在后台直摸控制器；主线程照旧
            // 同步刷新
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
    private var controller: AVPictureInPictureController?
    private let playbackProxy = SoftwarePiPPlaybackDelegateProxy()

    override init() {
        super.init()
        playbackProxy.onSetPlaying = { [weak self] playing in
            self?.pipUserPaused = !playing
            self?.onUserPlayStateChanged?(playing)
        }
    }
    private var possibleObservation: NSKeyValueObservation?
    /// 退休的旧控制器（2.3.0 闪退修复 H1/H2）：建新控制器时旧控制器不立即释放，
    /// 连同它的 KVO 观察一起进池，等新控制器 possible 评估有进展或兜底计时到时
    /// 再释放。系统对旧控制器的 possible 评估回调可能仍在途，立即释放会让回调
    /// 落到已释放的控制器上——6 次闪退全是这个组合（格式变化 → 重建控制器 →
    /// 1.3–10.5 秒后进程死亡）
    private struct RetiredPiPController {
        let controller: AVPictureInPictureController
        let observation: NSKeyValueObservation?
    }
    private var retiredControllers: [RetiredPiPController] = []
    /// 退休池兜底释放计时（2.3.0 闪退修复）：每次有旧控制器进池就重约 15 秒——
    /// 新控制器评估迟迟无进展时池子不无限滞留；计时按最新一次进池起算，单只
    /// 控制器滞留不超过 15 秒（6 次闪退的延迟上限是 10.5 秒，留有余量）
    private var retireReleaseWork: DispatchWorkItem?
    private var startWatchdog: DispatchWorkItem?
    private var lastStartManual = false
    /// 本次成窗是否手动（与系统桥同口径）：播放页
    /// 前台收窗守卫放行手动窗、收非手动窗
    var lastStartWasManual: Bool { lastStartManual }
    /// 桥自己发出的启动请求在途：willStart 到达时
    /// 无在途请求 = 系统自动小窗（canStart…Inline）
    /// 自行启动，lastStartManual 是上一次手动尝试
    /// 的残值，不能拿它判本次失败要不要 toast
    private var startRequestInFlight = false
    /// 自动启动失败重试额度（《后台播放标准》：出
    /// 不来重试一次、再不行降级声音）：每次新的自
    /// 动/手动启动重置，重试本身不重置防无限循环
    private var autoStartRetryUsed = false
    /// 场景未激活挂起的启动请求（2.2.10，与系统内核
    /// 桥同口径）：启动瞬间场景不在 ForegroundActive
    /// 时不硬调（必被 AVKitErrorDomain -1001 拒绝），
    /// 挂起等场景回激活后补启一次；再失败走既有降
    /// 级（播放不暂停、后台音频续播）
    private var sceneDeferredStartManual: Bool?
    private var sceneActivationObserver: NSObjectProtocol?
    private var sceneRetryInFlight = false
    /// 补启代次取样（2.2.16）：播放页注入，返回引擎
    /// 的装载+恢复接管合成代次；登记挂起时记下当时
    /// 值，补启触发时若已推进，说明期间引擎已被页
    /// 内恢复接管（续播/重装），本次补启作废
    var deferredGenerationProvider: (() -> Int)?
    private var sceneDeferredGeneration: Int?
    /// 页内表面呈上取样（2.2.16）：播放页注入，查软
    /// 件渲染视图是否已挂回页内层在屏上；在屏上 =
    /// 用户正看着播放页，此时把小窗拉起来只会让页
    /// 面盖上黑底占位层（诊断 §3.1），补启作废
    var deferredPresentedProvider: (() -> Bool)?
    /// 待启动登记（修复轮 17）：start 时控制器刚被重建
    /// （图层已换），新控制器 possible 尚未评估——先
    /// 登记，等 possible 翻真后经 KVO 回调补启，不再
    /// 对刚建的新控制器立即 start 注定落空
    private var pendingStart = false
    private var pendingStartManual = false
    /// 恢复沉降窗口截止时刻（修复轮 35）：willStop 时
    /// 置为当前时刻 +0.6 秒，refreshController 在窗口
    /// 内跳过重建逻辑，治小窗返回播放页那一瞬的抖动
    private var restoreSettleUntil: TimeInterval = 0
    private var pendingWatchdog: DispatchWorkItem?
    /// 对齐快照序列（修复轮 23）：启动请求时刻起每
    /// 秒一行、共 5 秒，把时间基时刻与末帧 PTS 的差
    /// 值摆到明面上；小窗开始/关闭/失败即取消
    private var alignmentSnapshotWorks: [DispatchWorkItem] = []

    /// 核对小窗源（coordinator 在入窗、内核状态/进度
    /// 回调里高频调用）：源未就绪（未上屏）直接返回；
    /// 没有控制器就自建一只；内核换掉 displayLayer
    /// （格式描述变化）就按新图层重建——旧控制器绑
    /// 的是已不在画面里的旧图层，继续用必然落空。
    /// 小窗进行中不重建（不亲手拆正在播的小窗）
    func refreshController() {
        // 主线程守卫（227）：拆建控制器只许主线
        // 程，后台调进来投主队列重跑，不再靠
        // dispatchPrecondition 断言杀进程
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.refreshController()
            }
            return
        }
        guard let source = sourceProvider?() else {
            // 源取不到但手里还有控制器（修复轮 18 埋点）：
            // 它绑的图层可能已是旧图层——只在进入缺失
            // 态时告警一条，恢复后复位，不逐次刷屏
            if controller != nil, !sourceMissingLogged {
                sourceMissingLogged = true
                DiaryStore.shared.add(
                    "软件内核小窗：小窗源暂不可用（容器未入窗或内核未就绪），现有控制器保留待源恢复"
                )
            }
            return
        }
        sourceMissingLogged = false
        playbackProxy.player = source.player
        playbackProxy.tap = source.tap
        // 恢复沉降窗口（修复轮 35）：小窗关闭、界面恢
        // 复的那一拍里源会瞬时翻动（宿主重挂），此时
        // 按格式标记重建控制器纯属添乱——窗口内只更
        // 新代理引用，不重建、不记健康行
        if CACurrentMediaTime() < restoreSettleUntil { return }
        noteLayerHealth(source: source)
        let formatToken = source.tap.formatToken
        if let controller,
           controller.contentSource?.sampleBufferDisplayLayer
               === source.layer {
            // 同层不等于不用重建（修复轮 20）：控制器建成
            // 时层还没有格式描述的话，possible 可能永不
            // 翻真——格式描述后来出现时要按现有层重建一只新控制器
            if builtFormatToken != formatToken, !isActive {
                if builtFormatToken == nil {
                    // 控制器建在层尚无格式描述时（修复轮 20）：
                    // possible 可能终生不翻真，按新格式重建——旧控制器
                    // 先进退休池，等新控制器评估完成再释放（2.3.0 闪退修复）
                    DiaryStore.shared.add(
                        "软件内核小窗：绑定层格式描述变化"
                            + "（建时无 → 现 \(formatToken ?? "无")），"
                            + "重建控制器（旧控制器进退休池）"
                    )
                    buildController(source: source)
                } else {
                    // 层已有格式描述、只是尺寸变了（2.2.22 第 2/4 集闪退
                    // 的组合）：复用旧控制器，不拆不建——AVKit 会随新格式帧
                    // 自行重估 possible；立即拆旧控制器正是闪退根因
                    // （H1/H2）。跨集格式变化另有旁路兜底（新格式帧到时旧层
                    // 直接丢弃重建），正常不到这里
                    DiaryStore.shared.add(
                        "软件内核小窗：绑定层格式描述变化"
                            + "（建时 \(builtFormatToken ?? "无")"
                            + " → 现 \(formatToken ?? "无")），"
                            + "复用旧控制器不重建（2.3.0 闪退修复）"
                    )
                    builtFormatToken = formatToken
                }
            }
            return
        }
        guard !isActive else { return }
        // 控制器只在层拿到格式描述之后才自建（修复轮 20）：
        // 抢先在无格式的层上建控制器，是 possible 恒假
        // 的头号嫌疑——入窗瞬间层往往还没吃到第一帧
        guard formatToken != nil else {
            if !formatWaitLogged {
                formatWaitLogged = true
                DiaryStore.shared.add(
                    "软件内核小窗：采样层尚无格式描述，控制器"
                        + "延后自建（层 \(ObjectIdentifier(source.layer))）"
                )
            }
            return
        }
        buildController(source: source)
    }

    /// 采样层健康埋点（修复轮 18 设立，轮 22 改对自有
    /// 层取证）：每次核对时看绑定层身份、层状态、帧供
    /// 给状态。层 failed 的 flush 自愈自轮 22 起归帧
    /// 旁路（层的主人）负责，桥不再代冲；帧状态优先
    /// 报旁路的实际入队数——旧版「帧带 CVPixelBuffer」
    /// 只证明内核渲染视图手里有帧，不证明帧进了被绑
    /// 的层（轮 22 定性正是栽在这里）
    private func noteLayerHealth(
        source: (layer: AVSampleBufferDisplayLayer, player: KSMEPlayer,
                 tap: SoftwarePiPFrameTap)
    ) {
        let layerID = ObjectIdentifier(source.layer)
        let metalView = source.player.videoOutput as? MetalPlayView
        let frameState: String
        // 去重键用的帧状态类别（2.2.8）：入队计数每拍必
        // 变，若进整行比较，去重永远不命中、采样行以帧
        // 率刷屏（真机 5 分钟 166 行挤掉真证据）；类别
        // 只记四态，计数仍留在落行的正文里
        let frameStateKind: String
        if source.tap.enqueuedCount > 0 {
            frameState = "帧带 CVPixelBuffer（自有层已入队"
                + " \(source.tap.enqueuedCount) 帧）"
            frameStateKind = "已入队"
        } else if let pixelBuffer = metalView?.pixelBuffer {
            frameState = pixelBuffer.cvPixelBuffer != nil
                ? "帧带 CVPixelBuffer（自有层尚未入队）"
                : "帧无 CVPixelBuffer（帧只走 Metal 直渲，自有层无帧）"
            frameStateKind = pixelBuffer.cvPixelBuffer != nil
                ? "尚未入队" : "无CVPixelBuffer"
        } else {
            frameState = "尚无解码帧"
            frameStateKind = "尚无解码帧"
        }
        // 控制器绑层与本行层同行对照（修复轮 20）：下个
        // 回合一眼看出控制器绑的是不是正在出画面的层
        let boundLayer = controller?.contentSource?
            .sampleBufferDisplayLayer
        let boundText: String
        if let boundLayer {
            boundText = boundLayer === source.layer
                ? "控制器绑层 同层"
                : "控制器绑层 \(ObjectIdentifier(boundLayer))（与本行层不同）"
        } else {
            boundText = "控制器 未建"
        }
        // 图层树取证（修复轮 21，条目 0(b)）：2.0.4 日记
        // 里层身份/状态/帧都对，唯独没记层在不在窗口图
        // 层树、bounds 多大——采样层若未入树或尺寸为零，
        // 系统对 possible 的评估同样终生不翻真。父链记
        // superlayer 向上四级类名，无父层直记「未入树」
        var superChain: [String] = []
        var superNode = source.layer.superlayer
        while let current = superNode, superChain.count < 4 {
            superChain.append(String(describing: type(of: current)))
            superNode = current.superlayer
        }
        let chainText = superChain.isEmpty
            ? "未入树"
            : superChain.joined(separator: " ← ")
        let layerBounds = source.layer.bounds
        let treeParts: [String] = [
            "层框 \(Int(layerBounds.width))×\(Int(layerBounds.height))",
            "父链 \(chainText)",
            "宿主入窗 \(metalView?.window != nil)",
        ]
        let treeText = treeParts.joined(separator: " · ")
        let lineParts: [String] = [
            "层 \(layerID)",
            "状态 \(source.layer.status.rawValue)",
            "readyForDisplay \(source.layer.isReadyForDisplay)",
            "格式 \(source.tap.formatToken ?? "无")",
            "possible \(isPossible)",
            "\(frameState)",
            "\(boundText)",
            "\(treeText)",
            "\(source.tap.healthSummary)",
        ]
        let line = lineParts.joined(separator: " · ")
        // 去重按稳定键（2.2.8）：层身份/状态/格式/绑层/
        // 树形/帧类别/速率任一变化才落行，计数与 PTS 的
        // 每拍跳动不再触发；正文仍记完整行（含计数）
        let stableKeyParts: [String] = [
            "\(layerID)",
            "\(source.layer.status.rawValue)",
            "\(source.layer.isReadyForDisplay)",
            "\(source.tap.formatToken ?? "无")",
            "\(isPossible)",
            "\(frameStateKind)",
            "\(boundText)",
            "\(treeText)",
            "\(source.tap.healthKey)",
        ]
        let stableKey = stableKeyParts.joined(separator: "|")
        guard stableKey != lastHealthLine else { return }
        lastHealthLine = stableKey
        DiaryStore.shared.add("软件内核小窗采样层：\(line)")
    }

    private func buildController(
        source: (layer: AVSampleBufferDisplayLayer, player: KSMEPlayer,
                 tap: SoftwarePiPFrameTap)
    ) {
        // 拆建只许主线程（2.3.0 闪退修复；227
        // 把断言换守卫）：dispatchPrecondition
        // 在非主线程直接 SIGTRAP 杀进程，226
        // 回网页后的崩溃正是这个形态——守卫投
        // 主队列重跑，效果一样但不崩
        if !Thread.isMainThread {
            DiaryStore.shared.add(
                "软件内核小窗：建控制器被后台调用，"
                    + "投主线程重跑（227 崩溃修）")
            DispatchQueue.main.async { [weak self] in
                self?.refreshController()
            }
            return
        }
        teardownController()
        builtFormatToken = source.tap.formatToken
        formatWaitLogged = false
        playbackProxy.player = source.player
        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: source.layer,
            playbackDelegate: playbackProxy
        )
        let created = AVPictureInPictureController(
            contentSource: contentSource)
        created.delegate = self
        created.canStartPictureInPictureAutomaticallyFromInline
            = autoStartEnabled
        controller = created
        possibleObservation = created.observe(
            \AVPictureInPictureController.isPictureInPicturePossible,
            options: [.initial, .new]
        ) { [weak self, weak layer = source.layer] controller, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                // 退休控制器的观察回调（2.3.0 闪退修复 H2）：
                // 旧控制器仍在退休池里时，它的 possible 变化不再写桥状态——
                // 桥只认当前控制器；旧观察的回调到这里即丢弃，不碰
                // isPossible、不触发待启动补启
                guard controller === self.controller else { return }
                let value = controller.isPictureInPicturePossible
                guard value != self.isPossible else { return }
                self.isPossible = value
                DiaryStore.shared.add(
                    "软件内核小窗 possible 变为 \(value)"
                        + "（层 \(layer.map { "\(ObjectIdentifier($0))" } ?? "无")"
                        + " 图层状态 \(layer?.status.rawValue ?? -1)）"
                )
                // 新控制器 possible 评估有进展（2.3.0 闪退修复）：
                // 系统已开始评估新控制器，旧控制器的评估当已结束——
                // 退休池此刻释放（另有 15 秒兜底计时）
                self.releaseRetiredControllers(reason: "新控制器 possible 评估已变化")
                // 控制器重建后登记的待启动（修复轮 17）：
                // possible 翻真即补启，只消费一次
                if value { self.startPendingIfNeeded() }
            }
        }
        isPossible = created.isPictureInPicturePossible
        DiaryStore.shared.add(
            "软件内核小窗桥已自建控制器"
                + "（supported=\(AVPictureInPictureController.isPictureInPictureSupported())"
                + " possible=\(isPossible)"
                + " 绑定层 \(ObjectIdentifier(source.layer))"
                + " 图层状态 \(source.layer.status.rawValue)"
                + " 格式 \(builtFormatToken ?? "无")"
                + " 时长 \(safeSecondsInt(source.player.duration)) 秒）"
        )
        // 创建时刻取证（修复轮 23）：小窗的文档级前置
        // 条件 UIBackgroundModes 含 audio——工程配置
        // 里有不等于运行时读得到，这里读 Bundle 实际
        // 值落盘；系统是否已来查过回放代理同行对照
        let backgroundModes = Bundle.main.object(
            forInfoDictionaryKey: "UIBackgroundModes"
        ) as? [String] ?? []
        DiaryStore.shared.add(
            "软件内核小窗取证：运行时 UIBackgroundModes"
                + "=\(backgroundModes)"
                + "（含 audio：\(backgroundModes.contains("audio"))）"
                + " · 回放代理此前已被系统查询："
                + "\(playbackProxy.hasBeenQueried)"
        )
        // 待启动补启兜底（修复轮 20）：新控制器开局
        // possible 即为真时，KVO 的「变化」回调不会再
        // 触发（值与桥内 isPossible 相同被去重），待启动
        // 登记会卡到 6 秒看门狗——这里主动汇一次消费
        if isPossible {
            DispatchQueue.main.async { [weak self] in
                self?.startPendingIfNeeded()
            }
        }
    }

    private func teardownController() {
        // 主线程守卫（227，与 buildController 同
        // 口径）：旧版 dispatchPrecondition 断言
        // 在后台直接 SIGTRAP，现投主队列重跑。
        // 强捕获到执行完，桥被页释放也拆得干净
        if !Thread.isMainThread {
            DiaryStore.shared.add(
                "软件内核小窗 teardown 被后台调用，"
                    + "投主线程重跑（227 崩溃修）")
            DispatchQueue.main.async {
                self.teardownController()
            }
            return
        }
        DiaryStore.shared.add(
            "软件内核小窗 teardown：控制器="
                + (controller == nil ? "空" : "在")
                + " · 小窗进行中=\(isActive)"
                + "（227 崩溃取证）")
        startWatchdog?.cancel()
        startWatchdog = nil
        startRequestInFlight = false
        // isActive 同步复位（2.3.0，症状 1 H2）：控制器
        // 被拆时旧控制器的 didStop 再也发不出来，桥旗
        // 永久卡 true——回前台恢复、延迟复查、三路自愈、
        // 画面占位同时被堵死且无日记。控制器已死，会话
        // 已不存在，旗必须随控制器一起复位
        if isActive {
            DiaryStore.shared.add(
                "软件内核小窗：控制器拆除时 isActive 仍为真，同步复位（防 didStop 丢失卡死）"
            )
            isActive = false
            onActivityChanged?(false)
        }
        // 场景挂起补启一并作废（2.2.10）
        clearSceneDeferredStart()
        sceneRetryInFlight = false
        cancelAlignmentSnapshots()
        // 旧控制器进退休池、不立即释放（2.3.0 闪退修复 H1/H2）：
        // 系统对旧控制器的 possible 评估回调可能仍在途，立即释放会让
        // 回调落到已释放的控制器上（6 次闪退全是这个组合）。
        // 旧 KVO 观察一并进池、不立即失效——失效与在途通知交错时同样
        // 会访问已释放的观察对象；其回调凭控制器身份识别后丢弃（见
        // buildController 的 KVO 回调守门）。释放时机：新控制器
        // possible 评估有进展（KVO 翻值）或 15 秒兜底到时
        if let oldController = controller {
            // 退休前先摘自动启动：旧控制器在池里最长
            // 滞留 15 秒，标志还开着的话退后台时系统
            // 可能拿旧层那只自动进小窗，与新控制器抢
            oldController
                .canStartPictureInPictureAutomaticallyFromInline
                = false
            retiredControllers.append(
                RetiredPiPController(
                    controller: oldController,
                    observation: possibleObservation
                )
            )
            scheduleRetiredControllersRelease()
        }
        controller = nil
        // 观察槽只摘引用、不失效——旧观察对象已在退休池里续命，
        // 置空只是把槽让给新控制器；失效发生在释放退休池时
        possibleObservation = nil
        builtFormatToken = nil
    }

    /// 退休池兜底释放计时（2.3.0 闪退修复）：每次有旧控制器进池就重约 15 秒——
    /// 新控制器评估迟迟无进展时池子不无限滞留；计时按最新一次进池起算，单只
    /// 控制器滞留不超过 15 秒（6 次闪退的延迟上限是 10.5 秒，留有余量）
    private func scheduleRetiredControllersRelease() {
        retireReleaseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.releaseRetiredControllers(reason: "15 秒兜底到时")
        }
        retireReleaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
    }

    /// 释放退休池里的旧控制器（2.3.0 闪退修复）：新控制器 possible 评估有进展、
    /// 15 秒兜底到时调用。释放时才置 delegate=nil、失效 KVO 观察——此刻系统
    /// 对旧控制器的评估早已结束，回调不会再落到已释放对象上。
    /// 注意：isActive 不在这里复位——退休的控制器重建时从未 active（重建守门
    /// !isActive），桥旗只属于当前控制器；isActive 复位仍只在 teardownController 里
    private func releaseRetiredControllers(reason: String) {
        guard !retiredControllers.isEmpty else { return }
        retireReleaseWork?.cancel()
        retireReleaseWork = nil
        let count = retiredControllers.count
        for retired in retiredControllers {
            retired.controller.delegate = nil
        }
        // 观察随池子清空一并失效（NSKeyValueObservation 析构即失效）
        retiredControllers.removeAll()
        DiaryStore.shared.add(
            "软件内核小窗：已释放 \(count) 只退休控制器（\(reason)）"
        )
    }

    /// 拆除时摘自动小窗标志（小窗规则：只限播放
    /// 界面）：只摘控制器上的标志、不动 autoStartEnabled
    /// 属性——表面重建后 refreshAutoStart 会按属性补回；
    /// 控制器被系统短暂续命时也不会在非播放界面
    /// 退后台自动进小窗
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

    /// 把自动启动标志以本 App 设置为准刷到当前控制器
    func refreshAutoStart() {
        let value = autoStartEnabled
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.controller?
                    .canStartPictureInPictureAutomaticallyFromInline
                    = value
            }
            return
        }
        controller?.canStartPictureInPictureAutomaticallyFromInline
            = value
    }

    /// 场景未激活挂起（2.2.10，与系统内核桥同口径、
    /// 共用 PiPBridge 的场景判定）：登记本次启动请
    /// 求，场景回 ForegroundActive 后自动补启一次；
    /// 挂起与补启各落一行日记
    private func deferStartUntilSceneActive(manual: Bool) {
        sceneDeferredStartManual = manual
        // 补启校验快照（2.2.16）：记下登记这一刻的引
        // 擎代次，触发时对照——旧版无此校验，退后台
        // 兜底 start 挂起的补启会在用户回前台的
        // didActivate 那一刻迟到启动小窗，与页面的回
        // 前台恢复并发抢同一引擎（诊断 §2.2 毒丸）
        sceneDeferredGeneration = deferredGenerationProvider?()
        DiaryStore.shared.add(
            "软件内核小窗启动挂起：场景未激活，待回前台激活后补启")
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
                // 次已推进，或页内表面已经呈上）时，本
                // 次补启是退后台周期的过期登记——作废
                // 不启，不与页内恢复并发。合法补启（页
                // 面尚未接管、表面未呈上）不受影响，既
                // 有「重试一次」口径原样
                if self.deferredStartIsStale {
                    DiaryStore.shared.add(
                        "软件内核小窗启动补启作废：页面已回前台"
                            + "且引擎已被页内恢复接管，不与页内恢复并发")
                    return
                }
                self.sceneRetryInFlight = true
                DiaryStore.shared.add(
                    "软件内核小窗启动补启：场景已回前台激活，补启一次")
                self.start(manual: manual)
            }
    }

    /// 挂起补启是否已过期（2.2.16）：登记后引擎代次
    /// 被页内恢复推进、或页内表面已经呈上，任一成
    /// 立即过期。两个取样都未注入（旧接线）时按未过
    /// 期处理，保持原行为
    private var deferredStartIsStale: Bool {
        if let provider = deferredGenerationProvider,
           let atDefer = sceneDeferredGeneration,
           provider() != atDefer {
            return true
        }
        if deferredPresentedProvider?() == true {
            return true
        }
        return false
    }

    /// 作废挂起登记（启动成功/停止/拆除时调用），
    /// 防已过时的补启迟到触发
    private func clearSceneDeferredStart() {
        sceneDeferredStartManual = nil
        sceneDeferredGeneration = nil
        if let observer = sceneActivationObserver {
            NotificationCenter.default.removeObserver(observer)
            sceneActivationObserver = nil
        }
    }

    /// 控制器真实活动状态（2.2.16）：AVKit 侧的地面
    /// 真值，供引擎经控制面查「小窗会话是否真的在
    /// 跑」（与桥自身 isActive 互为对照，见
    /// Coordinator.kernelPiPActuallyActive）
    var controllerIsActive: Bool {
        controller?.isPictureInPictureActive ?? false
    }

    /// 小窗已在播或启动在途（应用内小窗）：离场启动
    /// 时 isActive 未翻真，托管/拆除守门一并算进行中
    var isActiveOrStarting: Bool {
        isActive || pendingStart || startRequestInFlight
            || sceneDeferredStartManual != nil
            || autoStartRetryWork != nil
    }

    func start() { start(manual: true) }

    /// 启动小窗：先核对小窗源；图层没变（控制器还是
    /// 原来那只）走 startNow 立即启动；图层刚被换掉、
    /// 控制器在本调用里被重建时，新控制器 possible
    /// 必然尚未翻真，立即 start 注定落空（诊断报告
    /// §1.5 嫌疑 2）——改登记待启动，等 possible 的
    /// KVO 翻真后补启（复用系统桥的 pending 模式），
    /// 6 秒仍未翻真按手动失败给 toast、不静默
    func start(manual: Bool) {
        start(manual: manual, isAutoRetry: false)
    }

    private func start(manual: Bool, isAutoRetry: Bool) {
        // 新会话复位回 App 标记（2.3.0，症状 2）：上一
        // 次点窗回 App 的标记只属于上一只小窗
        restoreRequested = false
        pipUserPaused = false
        if !isAutoRetry {
            autoStartRetryUsed = false
        }
        // 无帧不开窗（03:52 日记）：引擎 loading/恢复重开时层
        // readyForDisplay=false、末 PTS 无，硬开只得到竖版黑窗
        // 且窗内重开重置时间线。手动提示、自动重试一次
        if let source = sourceProvider?(),
           !source.layer.isReadyForDisplay || source.tap.formatToken == nil {
            DiaryStore.shared.add("软件内核小窗启动拦截：采样层尚无可显示帧，不开黑窗")
            if manual { onFailed?("画面加载中，稍后再开小窗") }
            else { scheduleAutoStartRetry() }
            return
        }
        let controllerBefore = controller
        refreshController()
        guard let controller else {
            DiaryStore.shared.add(
                "软件内核小窗启动请求但控制器未就绪（源未上屏）")
            if manual {
                onFailed?("小窗暂不可用")
            } else {
                // 自动路径：源尚未备好不是定局，1 秒
                // 后重试一次（优化轮 ㉖）
                scheduleAutoStartRetry()
            }
            return
        }
        if controller !== controllerBefore {
            pendingStart = true
            pendingStartManual = manual
            DiaryStore.shared.add(
                "软件内核小窗：控制器刚重建，登记待启动等 possible 翻真"
            )
            pendingWatchdog?.cancel()
            let watchdog = DispatchWorkItem { [weak self] in
                guard let self, self.pendingStart, !self.isActive
                else { return }
                self.pendingStart = false
                DiaryStore.shared.add(
                    "软件内核小窗：重建后 6 秒 possible 仍未翻真"
                )
                // 场景挂起补启在途时不抢先 toast（2.2.10）：
                // 补启成败未定，先弹「暂不可用」会误导
                if self.pendingStartManual,
                   self.sceneDeferredStartManual == nil {
                    self.onFailed?("小窗暂不可用")
                }
            }
            pendingWatchdog = watchdog
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 6, execute: watchdog)
            // 门控拆除（修复轮 23）：登记之外同时立即
            // 调一次系统启动——这是点小窗路径上最后一
            // 条 possible 门控（新控制器未评估完就只等
            // 不调）。立即调一次逼系统表态：要么失败回
            // 调把原因说出来，要么无响应由 2.5 秒看门
            // 狗落盘；待启动登记保留作兜底，didStart
            // 会把登记与看门狗一并清掉，不会重复启动
            startNow(manual: manual)
            return
        }
        startNow(manual: manual)
    }

    /// 自动启动重试（优化轮 ㉖）：回桌面那一瞬间小
    /// 窗源可能还没备好（控制器未建 / possible 未
    /// 翻真），一次启动落空就静默失败、用户无感知。
    /// 自动路径（manual=false）失败后 1 秒重试一次，
    /// 只重试一次、成功即清；手动路径不重试（失败
    /// 立即 toast，让用户自己再点）
    private var autoStartRetryWork: DispatchWorkItem?
    private func scheduleAutoStartRetry() {
        guard autoStartRetryWork == nil, !autoStartRetryUsed
        else { return }
        autoStartRetryUsed = true
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.autoStartRetryWork = nil
            guard !self.isActive else { return }
            // 过期不重试：页内已恢复接管/表面已呈上时，
            // 迟到的自动重试不许再把小窗拉起来遮挡
            guard !self.deferredStartIsStale else {
                DiaryStore.shared.add(
                    "软件内核小窗自动启动重试作废：已过期（页内已接管）"
                )
                return
            }
            DiaryStore.shared.add(
                "软件内核小窗自动启动重试一次（回桌面时首启未就绪）"
            )
            self.start(manual: false, isAutoRetry: true)
        }
        autoStartRetryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    /// 待启动补启（修复轮 17）：possible 翻真时由 KVO
    /// 回调汇到这里，只消费一次
    private func startPendingIfNeeded() {
        guard pendingStart, isPossible, !isActive,
              controller != nil else { return }
        pendingStart = false
        pendingWatchdog?.cancel()
        pendingWatchdog = nil
        startNow(manual: pendingStartManual)
    }

    /// 启动小窗本体：possible 为 false 也照样调系统
    /// 启动（KVO 值可能滞后于系统内部状态）——成败由
    /// delegate 回调与 2.5 秒看门狗兜底：手动启动
    /// 失败/无响应才经 onFailed 给页面 toast，后台
    /// 自动兜底的失败只记日记、不打扰用户
    private func startNow(manual: Bool) {
        guard let controller else { return }
        lastStartManual = manual
        // 场景预检（2.2.10，与系统内核桥同口径）：
        // 场景不在 ForegroundActive 时硬调必被 AVKit
        // 以 -1001 拒绝——不调，挂起待回激活后补启
        // 一次；补启时仍未激活则不再挂起，按既有降
        // 级收尾（只记日记/手动才 toast，播放不暂停）
        if !PiPBridge.sceneIsForegroundActive() {
            if sceneRetryInFlight {
                sceneRetryInFlight = false
                DiaryStore.shared.add(
                    "软件内核小窗补启时场景仍未激活，放弃本次启动（声音继续播）")
                if manual { onFailed?("小窗暂不可用") }
                return
            }
            deferStartUntilSceneActive(manual: manual)
            return
        }
        // 请求时刻音频会话复核（修复轮 21，条目 0(c)）：
        // category 不是 .playback 时系统同样不给
        // possible——此前只查过系统内核链，这里在每次
        // 启动请求落一行软件链的实测值
        let audioSession = AVAudioSession.sharedInstance()
        DiaryStore.shared.add(
            "软件内核小窗启动请求（manual=\(manual) possible=\(isPossible)）"
                + " 音频会话 category=\(audioSession.category.rawValue)"
                + " mode=\(audioSession.mode.rawValue)"
                + " 最近一次 setActive："
                + "\(PlaybackEngine.lastAudioSessionActivationNote ?? "无记录")"
        )
        startRequestInFlight = true
        controller.startPictureInPicture()
        beginAlignmentSnapshots()
        startWatchdog?.cancel()
        // 看门狗 2.5 秒（修复轮 16，与系统内核桥对齐）：
        // 采样缓冲小窗的系统评估（回放委托查询往返）
        // 可能超过旧版 1.2 秒，旧值会在小窗其实正在
        // 启动时抢先弹「暂不可用」，让用户以为点了没反应
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, !self.isActive else { return }
            self.sceneRetryInFlight = false
            self.startRequestInFlight = false
            DiaryStore.shared.add(
                "软件内核小窗启动 2.5 秒无响应（possible=\(self.isPossible)）")
            if self.lastStartManual {
                self.onFailed?("小窗暂不可用")
            } else {
                // 自动启动无响应同样只重试一次，再不
                // 行就降级声音继续播（不暂停、不 toast）
                self.scheduleAutoStartRetry()
            }
        }
        startWatchdog = watchdog
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 2.5, execute: watchdog)
    }

    func stop() {
        // 主线程守卫（227 崩溃修，与系统桥同口
        // 径）：后台恢复结论调进来时投主队列，
        // 强捕获到执行完
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.stop() }
            return
        }
        DiaryStore.shared.add("软件内核小窗停止请求")
        clearSceneDeferredStart()
        sceneRetryInFlight = false
        // isActive 同步复位（2.3.0，症状 1 H2）：停就是
        // 停，不等 didStop 回来兜底——控制器被重建或桥
        // 被释放时 didStop 可能永远不来，旗卡死后恢复
        // 链全堵。启动看门狗一并取消，否则复位后它会
        // 把已停的启动误判为「2.5 秒无响应」弹 toast
        if isActive {
            isActive = false
            // 真→假补发活动变化：引擎靠它重置卡死基线，
            // didStop 可能永不到，不能只等 delegate
            onActivityChanged?(false)
        }
        startWatchdog?.cancel()
        startWatchdog = nil
        // 待启动/自动重试一并取消（2.2.21，B3）：
        // 停就是停——已登记的待启动若在一条已失败
        // 的流上补启，会给死流再开一只小窗
        pendingStart = false
        pendingWatchdog?.cancel()
        pendingWatchdog = nil
        autoStartRetryWork?.cancel()
        autoStartRetryWork = nil
        startRequestInFlight = false
        controller?.stopPictureInPicture()
    }

    /// 对齐快照（修复轮 23）：启动请求时刻先记一行，
    /// 之后每秒一行共 5 秒——时间基当前时刻、自有层
    /// 末帧 PTS、两者差值、层状态、possible、
    /// supported 同行摆出。possible 若因时间线对齐
    /// 问题被系统判死，差值会直接露馅；若差值健康
    /// 而 possible 仍假，嫌疑就转到时间线之外
    private func beginAlignmentSnapshots() {
        cancelAlignmentSnapshots()
        logAlignmentSnapshot(moment: "启动请求时刻")
        for second in 1...5 {
            let work = DispatchWorkItem { [weak self] in
                self?.logAlignmentSnapshot(moment: "+\(second) 秒")
            }
            alignmentSnapshotWorks.append(work)
            DispatchQueue.main.asyncAfter(
                deadline: .now() + .seconds(second), execute: work)
        }
    }

    private func cancelAlignmentSnapshots() {
        alignmentSnapshotWorks.forEach { $0.cancel() }
        alignmentSnapshotWorks.removeAll()
    }

    private func logAlignmentSnapshot(moment: String) {
        guard let source = sourceProvider?() else {
            DiaryStore.shared.add(
                "软件内核小窗对齐快照（\(moment)）：小窗源不可用")
            return
        }
        let baseTime = source.tap.timebaseNowSeconds
        let lastPTS = source.tap.lastEnqueuedPTS
        let baseText = baseTime.map {
            String(format: "%.2f", $0)
        } ?? "无"
        let ptsText = lastPTS.map {
            String(format: "%.2f", $0)
        } ?? "无"
        let diffText: String
        if let baseTime, let lastPTS {
            diffText = String(format: "%+.2f", baseTime - lastPTS)
        } else {
            diffText = "无"
        }
        DiaryStore.shared.add(
            "软件内核小窗对齐快照（\(moment)）：时间基时刻"
                + " \(baseText) · 末帧 PTS \(ptsText)"
                + " · 差 \(diffText)"
                + " · 层状态 \(source.layer.status.rawValue)"
                + " · possible \(isPossible)"
                + " · supported"
                + " \(AVPictureInPictureController.isPictureInPictureSupported())"
        )
    }

    func runDeferredTeardown() {
        if !Thread.isMainThread {
            DispatchQueue.main.async {
                self.runDeferredTeardown()
            }
            return
        }
        let handler = deferredTeardownHandler
        deferredTeardownHandler = nil
        handler?()
        // 拆除真正执行完才放开强持有：执行中 coordinator
        // 靠 deferredTeardownOwner 续命，不会中途被释放
        deferredTeardownOwner = nil
    }

    func pictureInPictureControllerWillStartPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        // 退休控制器的回调（2.3.0 闪退修复）：旧控制器仍在退休池里时，
        // 它的 delegate 回调不再写桥状态——桥只认当前控制器
        guard controller === self.controller else { return }
        // 无桥发出的在途请求 = 系统自动小窗自行启
        // 动：清掉上一次手动尝试的残值，失败时不
        // 误弹手动 toast、走自动重试/降级
        if !startRequestInFlight {
            lastStartManual = false
        }
        startRequestInFlight = false
        // 已真启动：挂着的自动重试作废，防关窗后
        // 迟到触发把小窗重新拉起来
        autoStartRetryWork?.cancel()
        autoStartRetryWork = nil
        DiaryStore.shared.add("软件内核小窗即将开始")
    }

    func pictureInPictureControllerDidStartPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        guard controller === self.controller else { return }
        startWatchdog?.cancel()
        cancelAlignmentSnapshots()
        // 场景挂起补启已达成或已无意义，一并作废（2.2.10）
        clearSceneDeferredStart()
        sceneRetryInFlight = false
        // 待启动已达成，清掉登记与看门狗（修复轮 17）
        pendingWatchdog?.cancel()
        pendingWatchdog = nil
        pendingStart = false
        startRequestInFlight = false
        autoStartRetryUsed = false
        isActive = true
        onActivityChanged?(true)
        DiaryStore.shared.add("软件内核小窗已开始")
    }

    /// 即将停止（修复轮 23 补齐）：事件代理六个回调
    /// 里此前唯一缺席的一个，补上后 willStart →
    /// didStart → willStop → didStop 全程有行可查
    func pictureInPictureControllerWillStopPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        // 退休控制器的回调（2.3.0 闪退修复）：同 willStart 守门——
        // 旧控制器的 willStop 绝不能置恢复沉降窗口
        guard controller === self.controller else { return }
        // 恢复沉降（修复轮 35）：接下来 0.6 秒是界面恢
        // 复的抖动期，refreshController 只更新代理引
        // 用、不重建控制器（见 restoreSettleUntil）
        restoreSettleUntil = CACurrentMediaTime() + 0.6
        DiaryStore.shared.add("软件内核小窗即将关闭（恢复沉降窗口 0.6 秒）")
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        // 退休控制器的回调（2.3.0 闪退修复）：同 willStart 守门——
        // 旧控制器的 didStop 绝不能清新控制器的 isActive
        guard controller === self.controller else { return }
        startWatchdog?.cancel()
        cancelAlignmentSnapshots()
        isActive = false
        onActivityChanged?(false)
        DiaryStore.shared.add("软件内核小窗已关闭")
        onStopped?()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        // 退休控制器的回调（2.3.0 闪退修复）：同 willStart 守门——
        // 旧控制器的失败绝不能给新会话弹 toast
        guard controller === self.controller else { return }
        startWatchdog?.cancel()
        cancelAlignmentSnapshots()
        // 无在途请求 = 系统自动小窗的失败（或看门狗
        // 已先报过）：不拿上一次手动残值弹 toast
        if !startRequestInFlight {
            lastStartManual = false
        }
        startRequestInFlight = false
        // 系统拒绝的原话（修复轮 23）：domain/code/
        // 描述之外把 underlying error 链逐层原文记
        // 下——顶层描述常是笼统的「操作无法完成」，
        // 真正原因（层/时间线/音频会话）多在链的下层
        DiaryStore.shared.add(
            "软件内核小窗启动失败（系统原话）："
                + Self.describeErrorChain(error)
        )
        // 场景未激活的 -1001（2.2.10）：预检与调用之
        // 间场景刚离开 ForegroundActive 的竞态——不
        // 算终局失败，挂起待回激活后补启一次；补启
        // 再失败才走下方既有降级（手动才 toast，播
        // 放不暂停）
        if PiPBridge.isSceneActivationStartError(error),
           !sceneRetryInFlight {
            deferStartUntilSceneActive(manual: lastStartManual)
            return
        }
        sceneRetryInFlight = false
        if lastStartManual {
            onFailed?("小窗启动失败，请重试")
        } else {
            // 自动启动失败重试一次，再不行降级声音
            // 继续播（播放不暂停、不 toast）
            scheduleAutoStartRetry()
        }
    }

    /// NSError 链原文（修复轮 23）：沿
    /// NSUnderlyingErrorKey 逐层展开（上限 5 层），
    /// 每层记 domain、code、localizedDescription，
    /// 有 localizedFailureReason 一并记
    private static func describeErrorChain(_ error: Error) -> String {
        var parts: [String] = []
        var current: NSError? = error as NSError
        var depth = 0
        while let nsError = current, depth < 5 {
            var line = "[\(depth)] \(nsError.domain)"
                + " code=\(nsError.code)"
                + " \(nsError.localizedDescription)"
            if let reason = nsError.localizedFailureReason {
                line += "（reason：\(reason)）"
            }
            parts.append(line)
            current = nsError.userInfo[NSUnderlyingErrorKey]
                as? NSError
            depth += 1
        }
        return parts.joined(separator: " → ")
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler
            completionHandler: @escaping (Bool) -> Void
    ) {
        // 落盘（修复轮 23）：此前此回调静默应允，系统
        // 有没有来要过恢复界面在日记里无迹可寻
        // 2.3.0（症状 2）：点小窗窗口回 App 的唯一信号——
        // 系统先调本代理、随后才停小窗（didStop）。记下
        // 标记供托管方区分「回 App」与「点 X 关闭」：回
        // App 时保持播放意图交前台接管，不静默暂停。
        // 播放页仍在时恢复走既有的 scenePhase/小窗落定
        // 触发点（已补 .failed 分支与延迟复查重试），这
        // 里不另起恢复、不抢跑
        // 退休控制器的回调（2.3.0 闪退修复）：旧控制器
        // 的恢复请求不置标记、不恢复界面——completionHandler
        // 仍须调用（回 false），否则系统侧恢复流程悬住
        guard controller === self.controller else {
            completionHandler(false)
            return
        }
        restoreRequested = true
        DiaryStore.shared.add(
            "软件内核小窗请求恢复界面（点小窗窗口回 App）")
        // 播放页仍以 fullScreenCover 呈现着，直接恢复即可
        completionHandler(true)
    }
}

// MARK: - 软件内核小窗自有采样层帧旁路（修复轮 22）

/// 自有采样层帧旁路（修复轮 22）：借内核采样层的路
/// 线在 2.0.5 真机被判死——App 侧条件全绿（层入树、
/// 层框非零、代理答案正常、音频会话正确、同层绑
/// 定），possible 仍恒假。KSPlayer 2.3.4 源码实证
/// 给出根因：MetalPlayView 的
/// AVSampleBufferDisplayView.enqueue 入队时把
/// PTS 写成 .zero、duration 写成 .invalid，并给
/// 每帧打 DisplayImmediately=true（真正的帧时间
/// 只出现在一行日志里，正确写法被注释掉）——系统
/// 拿这种帧建不起播放时间线，possible 在原理上
/// 不可能翻真。本类换打法：App 自建一只
/// AVSampleBufferDisplayLayer，用主队列定时器
/// （后台照常触发，CADisplayLink 退后台即停摆、
/// 小窗画面会冻住）在节拍上被动旁路渲染视图当前帧的
/// CVPixelBuffer（公开面 VideoOutput.pixelBuffer，
/// 只读、不改主渲染路径、不增加解码、不动主路
/// 帧），按播放器时钟（KSMEPlayer.
/// currentPlaybackTime）给每帧组带正确 PTS 与时
/// 长的 CMSampleBuffer 入队自有层；层挂
/// controlTimebase 锚主机时钟，锚点与速率随播放
/// 位置/倍速/暂停同步，让系统能建起播放时间线。
/// 宿主视图以 layerClass 承载该层、插在渲染视图
/// 最底层（MetalPlayView.didAddSubview 会把子视
/// 图约束钉满，尺寸天然跟随），不透明度保持 1、
/// 不隐藏——资格判定面前不做任何规避动作
final class SoftwarePiPFrameTap {
    /// 帧源（coordinator 注入）：宿主视图插入的渲
    /// 染视图、取当前帧的视频输出、取播放器时钟/
    /// 状态/倍速的内核本体，外加引擎暂停意图（取
    /// 不到引擎时为 nil，时间基判据退化为只看帧流）
    var frameSourceProvider:
        (() -> (hostView: UIView, output: VideoOutput,
                player: KSMEPlayer, enginePaused: Bool?)?)?
    /// 自有采样层（小窗桥绑它建控制器）
    var sampleLayer: AVSampleBufferDisplayLayer {
        hostView.sampleLayer
    }
    /// 当前格式标记（格式描述建立后才有，与旧版帧
    /// 尺寸标记同为「宽x高」格式）：桥按它决定控
    /// 制器自建/重建时机
    private(set) var formatToken: String?
    private(set) var enqueuedCount = 0
    private(set) var droppedCount = 0

    /// 承载自有层的宿主视图（2.3.0 闪退兜底：var——
    /// 新格式帧到时旧层直接丢弃、按新格式建一只新层，
    /// 宿主视图随之换新；旧版是 let，层身份终生不变）
    private var hostView = SoftwarePiPSampleView()
    /// 帧旁路节拍定时器：不用 CADisplayLink——它绑
    /// 场景的显示刷新，退后台/小窗浮在别的 App 上
    /// 时不再触发，采样层断粮、小窗画面停住一段
    /// 时间（声音照播）。DispatchSourceTimer 在主
    /// 队列上后台照常触发（音频后台模式保活），
    /// 60Hz 足够喂 ≤60fps 的帧，指针去重挡重复帧
    private var tickTimer: DispatchSourceTimer?
    /// 全速供帧判定（coordinator 注入）：小窗活动/
    /// 启动中或 App 不在前台时 60Hz 全速；前台正常
    /// 播放只为保 possible 资格，降到 15Hz 入队——
    /// 旧版前台也 60Hz 在主队列组第二条呈现路径，
    /// 与解码/SwiftUI 布局抢同一线程，是软件内核
    /// 独有的掉帧源。15Hz 仍持续喂带 PTS 的帧，
    /// 时间线不断；真机看日记 possible 是否回落
    var fullRateProvider: (() -> Bool)?
    private var lastProcessedAt: TimeInterval = 0
    /// 上一拍时刻：节拍间隔异常拉长时留一行日记，
    /// 下次真机能直接判后台节拍有没有停摆过
    private var lastTickAt: TimeInterval = 0
    private var started = false
    private weak var insertedHostView: UIView?
    private var timebase: CMTimebase?
    private var timebaseRate: Double = 0
    private var anchored = false
    /// 帧流中断标记：seek 冲刷/格式变化/换宿主后
    /// 置位，下一帧强制冲掉旧时间线样本并重锚
    private var timelineBroken = true
    private var formatDescription: CMVideoFormatDescription?
    private var formatKey = ""
    /// 当前帧像素格式的四字符码（修复轮 24 补记）：
    /// 此前健康行只有宽高，帧格式是什么一直没在明
    /// 面上——对照实验判读要拿它与实验的 BGRA 对照
    private var pixelFormatCode = ""
    private var lastFramePointer: UnsafeMutableRawPointer?
    /// 最近一帧成功入队的时刻（CACurrentMediaTime
    /// 时基，2.2.1 修复线 A）：时间基判据的帧流新
    /// 鲜度证据，0 = 尚无帧入队过
    private var lastFrameEnqueuedAt: TimeInterval = 0
    /// 「内核误报暂停被帧流抑制」已留痕标记（2.2.1
    /// 修复线 A）：同一次误报事件只记一行日记
    private var glitchSuppressionLogged = false
    private var lastPTS: Double = -1
    private var lastDuration: Double = 1.0 / 30.0
    private var firstEnqueueLogged = false
    private var failedFlushActive = false
    /// flush 发起时刻与结果已留痕标记（2.2.13，缺陷
    /// 6b）：flush 后恢复成败要有一行结果，见
    /// recoverLayerIfFailed
    private var failedFlushStartedAt: TimeInterval = 0
    private var failedFlushOutcomeLogged = false
    /// 软重建已用标记（2.2.18）：同一次失败事件内只
    /// 软重建一次，再失败即终局停用，不无限重建
    private var failedFlushRebuildDone = false
    /// 层终局停用标记（2.2.18）：梯子走完仍未恢复渲
    /// 染时置位，tick 静默放行、不再往死层里入队；
    /// 层自行回到 rendering 时清除并记一行恢复
    private var pipLayerDead = false
    private var lastLoggedRate: Double?

    func start() {
        guard !started else { return }
        started = true
        // 失败自愈状态随旁路重起复位（2.2.18）：旧版
        // start 不清 failedFlush*，上一次的失败事件
        // 状态会漏进新会话
        failedFlushActive = false
        failedFlushOutcomeLogged = false
        failedFlushRebuildDone = false
        pipLayerDead = false
        failedFlushStartedAt = 0
        var created: CMTimebase?
        _ = CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &created
        )
        timebase = created
        sampleLayer.controlTimebase = created
        sampleLayer.videoGravity = .resizeAspect
        lastTickAt = 0
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now(),
            repeating: 1.0 / 60.0,
            leeway: .milliseconds(2)
        )
        timer.setEventHandler { [weak self] in
            self?.tick()
        }
        timer.resume()
        tickTimer = timer
        DiaryStore.shared.add("软件内核小窗自有层旁路启动（等待解码帧）")
    }

    func stop() {
        guard started else { return }
        started = false
        tickTimer?.cancel()
        tickTimer = nil
        lastTickAt = 0
        hostView.removeFromSuperview()
        insertedHostView = nil
        DiaryStore.shared.add(
            "软件内核小窗自有层旁路停止（共入队 \(enqueuedCount) 帧"
                + " · 丢弃 \(droppedCount) 帧）"
        )
    }

    /// 时间线重置（换集）：旧集帧的时间线作废，下
    /// 一帧重锚；格式描述保留（同源换集多半同格
    /// 式，真变了会在帧处理里按新键重建）
    func resetTimeline() {
        timelineBroken = true
        lastPTS = -1
        lastFramePointer = nil
        sampleLayer.flush()
        DiaryStore.shared.add("软件内核小窗自有层时间线重置（换集）")
    }

    /// 自有层丢弃重建（2.3.0 闪退兜底，见 enqueueFrame）：
    /// 新格式帧到时旧层直接丢弃、按新格式建一只新层。旧宿主视图
    /// 随即脱挂；新宿主视图下一拍 tick 重新挂进渲染视图（insertedHostView
    /// 已清）；新层沿用同一时间基与 videoGravity；格式状态全清，
    /// 下一帧按新层首帧重建格式描述。桥按层身份变化重建控制器，
    /// 不再走「同层格式变化 → 重建」那条闪退路径。旧层对象本身由桥
    /// 的当前控制器（内容源）继续持有，直至控制器进退休池释放
    private func rebuildSampleLayer(
        previousFormatToken: String?, newFormatToken: String
    ) {
        hostView.removeFromSuperview()
        let newHostView = SoftwarePiPSampleView()
        hostView = newHostView
        insertedHostView = nil
        newHostView.sampleLayer.controlTimebase = timebase
        newHostView.sampleLayer.videoGravity = .resizeAspect
        formatDescription = nil
        formatKey = ""
        formatToken = nil
        pixelFormatCode = ""
        timelineBroken = true
        anchored = false
        lastPTS = -1
        lastFramePointer = nil
        DiaryStore.shared.add(
            "软件内核小窗自有层已丢弃重建（层建成格式 "
                + "\(previousFormatToken ?? "无") → 新帧格式 "
                + "\(newFormatToken)，旧层丢弃、按新格式建新层）"
        )
    }

    /// 时间基当前时刻（修复轮 23 对齐快照取证）：
    /// 与末帧 PTS 同行对照，差值即系统眼里这条时间
    /// 线与帧流的对齐程度
    var timebaseNowSeconds: Double? {
        guard let timebase else { return nil }
        let time = CMTimebaseGetTime(timebase)
        return time.isValid ? time.seconds : nil
    }

    /// 自有层末帧 PTS（修复轮 23 对齐快照取证）
    var lastEnqueuedPTS: Double? {
        lastPTS >= 0 ? lastPTS : nil
    }

    /// 健康摘要（桥的采样层健康行尾巴，与旧行同行
    /// 对照）：入队/丢弃计数、末帧 PTS、时间基速率
    var healthSummary: String {
        let ptsText = lastPTS >= 0
            ? String(format: "%.1f", lastPTS) : "无"
        let formatText = pixelFormatCode.isEmpty
            ? "无" : pixelFormatCode
        return "自有层入队 \(enqueuedCount) · 丢弃 \(droppedCount)"
            + " · 末 PTS \(ptsText) · 时间基 rate"
            + " \(String(format: "%.2f", timebaseRate))"
            + " · 像素格式 \(formatText)"
    }

    /// 健康行去重键（2.2.8）：入队/丢弃计数与末 PTS 每
    /// 拍必变，不能进比较键；只留时间基速率与像素格式
    /// 这类状态量，状态真变时采样行照常落
    var healthKey: String {
        let formatText = pixelFormatCode.isEmpty
            ? "无" : pixelFormatCode
        return "rate \(String(format: "%.2f", timebaseRate))"
            + " · 格式 \(formatText)"
    }

    /// OSType 四字符码原文（如 420v / BGRA）：像素
    /// 格式的纯数值形不可读，日记与健康行用四字符
    /// 形（修复轮 24）
    static func fourCharCode(_ type: OSType) -> String {
        let bytes: [UInt8] = [
            UInt8((type >> 24) & 0xff),
            UInt8((type >> 16) & 0xff),
            UInt8((type >> 8) & 0xff),
            UInt8(type & 0xff),
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "\(type)"
    }

    /// 旁路节拍（主队列定时器 60Hz，后台照常触发）：
    /// 取帧源 → 宿主视图跟随渲染视图 → 层 failed
    /// 自愈 → 时间基速率同步 → 新帧入队
    func tick() {
        guard started else { return }
        let tickNow = CACurrentMediaTime()
        if lastTickAt > 0, tickNow - lastTickAt > 0.5 {
            DiaryStore.shared.add(
                "软件内核小窗帧旁路节拍间隔"
                    + " \(String(format: "%.1f", tickNow - lastTickAt))"
                    + " 秒（节拍曾停摆，期间小窗画面无新帧）"
            )
            // 停摆后时间线已断：下一帧冲旧样本重锚，
            // 不让停摆前的排队帧在小窗里补播一截
            timelineBroken = true
            lastFramePointer = nil
        }
        lastTickAt = tickNow
        if fullRateProvider?() != true,
           tickNow - lastProcessedAt < 1.0 / 15.0 {
            return
        }
        lastProcessedAt = tickNow
        guard let source = frameSourceProvider?() else { return }
        if insertedHostView !== source.hostView {
            hostView.removeFromSuperview()
            source.hostView.insertSubview(hostView, at: 0)
            insertedHostView = source.hostView
            timelineBroken = true
        }
        // 小窗画幅：采样层宿主只占视频等比矩形，不铺满竖屏容器，
        // 否则系统按竖屏层框定小窗比例、横屏画面被卡在竖框里
        let natural = MainActor.assumeIsolated { source.player.naturalSize }
        let hostBounds = source.hostView.bounds
        if natural.width > 0, natural.height > 0,
           hostBounds.width > 0, hostBounds.height > 0 {
            let scale = min(hostBounds.width / natural.width,
                            hostBounds.height / natural.height)
            // 原点带上 bounds.origin：子视图 frame 在
            // 宿主 bounds 坐标系里，bounds 原点非零时
            // 只算居中偏移会把采样层整体错位一截
            let rect = CGRect(
                x: hostBounds.minX
                    + (hostBounds.width - natural.width * scale) / 2,
                y: hostBounds.minY
                    + (hostBounds.height - natural.height * scale) / 2,
                width: natural.width * scale,
                height: natural.height * scale
            )
            // 位置也要比：采样层先按全屏容器居中后，渲染视图
            // 随后缩成横屏等比框并自带居中偏移，此时采样层尺寸
            // 不变、只剩原点多偏一次，不校正会在主画面下方再
            // 露一份相同画面（2.3.8 真机上下重复）
            if abs(hostView.frame.origin.x - rect.origin.x) > 1
                || abs(hostView.frame.origin.y - rect.origin.y) > 1
                || abs(hostView.frame.width - rect.width) > 1
                || abs(hostView.frame.height - rect.height) > 1 {
                hostView.translatesAutoresizingMaskIntoConstraints = true
                for constraint in source.hostView.constraints
                where constraint.firstItem === hostView
                    || constraint.secondItem === hostView {
                    constraint.isActive = false
                }
                hostView.frame = rect
            }
        }
        if recoverLayerIfFailed() { return }
        syncTimebaseRate(player: source.player,
                         enginePaused: source.enginePaused)
        guard let pixelBuffer = source.output.pixelBuffer?
            .cvPixelBuffer else {
            // 内核冲刷（seek 等）后帧暂缺，下一帧按
            // 新时间线重锚；帧身份一并清掉——冲刷后
            // 的新帧可能复用同一块池化缓冲，只比指针
            // 会把它误判成旧帧跳过
            timelineBroken = true
            lastFramePointer = nil
            return
        }
        let pointer = Unmanaged.passUnretained(pixelBuffer)
            .toOpaque()
        guard pointer != lastFramePointer else { return }
        lastFramePointer = pointer
        enqueueFrame(pixelBuffer, player: source.player)
    }

    /// 层 failed 自愈（老桥逻辑移交，修复轮 22；2.2.18
    /// 改梯子）：同一层只冲一次、10 秒后无下文是旧版
    /// 的病根——flush 失败是第 5 次了（#44/#51/#52/
    /// #57/#64），#64 的 21:03 事件后窗内再无小窗行、
    /// 恢复结果无结论。新梯子（同一次失败事件内）：
    /// ① 层 failed → flush 一次，10 秒观察；
    /// ② 仍 failed → 软重建渲染管线（再 flush 一次＋
    /// 换新时间基＋清格式描述，下一帧重建）＋时间线
    /// 重锚，再观察 10 秒；
    /// ③ 仍未回到 rendering → 落一条终局结论行并停
    /// 用帧旁路（不再每拍往死层里入队，也不刷屏）；
    /// 层日后自行回到 rendering 时仍会记一行恢复、
    /// 清除停用标记。未知态同理：flush 后层离开
    /// failed 却停在未知态时继续进帧观察，满 10 秒
    /// 同样走软重建梯子。层对象本身不换（桥按层身
    /// 份绑定控制器，活动中小窗换层控制器跟不上），
    /// 每一步只记一行结论
    private func recoverLayerIfFailed() -> Bool {
        let status = sampleLayer.status
        // 终局停用后：层仍未渲染则静默放行（不再尝
        // 试、不刷屏）；层自行回到 rendering 说明
        // 底层已恢复，记一行并复位
        if pipLayerDead {
            if status == .rendering {
                pipLayerDead = false
                failedFlushActive = false
                failedFlushOutcomeLogged = false
                failedFlushRebuildDone = false
                failedFlushStartedAt = 0
                DiaryStore.shared.add(
                    "软件内核小窗自有层已恢复渲染（停用后自行恢复）"
                )
                return false
            }
            return true
        }
        if status == .failed {
            if !failedFlushActive {
                failedFlushActive = true
                failedFlushStartedAt = CACurrentMediaTime()
                failedFlushOutcomeLogged = false
                failedFlushRebuildDone = false
                sampleLayer.flush()
                timelineBroken = true
                DiaryStore.shared.add(
                    "软件内核小窗自有层状态 failed，已 flush 尝试恢复"
                )
            } else if CACurrentMediaTime() - failedFlushStartedAt > 10 {
                if !failedFlushRebuildDone {
                    failedFlushRebuildDone = true
                    failedFlushStartedAt = CACurrentMediaTime()
                    rebuildRenderPipeline()
                    DiaryStore.shared.add(
                        "软件内核小窗自有层 flush 后 10 秒仍未恢复，"
                            + "重建渲染管线（新时间基＋格式描述重建）再次尝试恢复"
                    )
                } else {
                    pipLayerDead = true
                    DiaryStore.shared.add(
                        "软件内核小窗自有层重建后 10 秒仍未恢复"
                            + "（状态持续 failed），帧旁路已停用"
                    )
                }
            }
            return true
        }
        if failedFlushActive, status == .rendering {
            failedFlushActive = false
            failedFlushOutcomeLogged = false
            failedFlushRebuildDone = false
            failedFlushStartedAt = 0
            DiaryStore.shared.add("软件内核小窗自有层已恢复渲染")
            return false
        }
        if failedFlushActive {
            // 层离开 failed 却没回到渲染（停在未知态）：
            // 2.2.13 只补了一行结果就撒手，#64 正是这
            // 个形状。本轮把它当作「未恢复」继续观察：
            // 未知态满 10 秒同样走软重建梯子，帧继续进
            // （未知层靠新帧才可能回到渲染，停喂反而
            // 断了恢复路）；重建后又 10 秒仍未渲染则
            // 终局停用并落结论行
            if !failedFlushOutcomeLogged {
                failedFlushOutcomeLogged = true
                failedFlushStartedAt = CACurrentMediaTime()
                DiaryStore.shared.add(
                    "软件内核小窗自有层 flush 后未恢复渲染"
                        + "（当前状态：\(Self.layerStatusText(status))）"
                )
            } else if CACurrentMediaTime() - failedFlushStartedAt > 10 {
                if !failedFlushRebuildDone {
                    failedFlushRebuildDone = true
                    failedFlushStartedAt = CACurrentMediaTime()
                    rebuildRenderPipeline()
                    DiaryStore.shared.add(
                        "软件内核小窗自有层 10 秒仍未恢复渲染"
                            + "（当前状态：\(Self.layerStatusText(status))），"
                            + "重建渲染管线（新时间基＋格式描述重建）再次尝试恢复"
                    )
                } else {
                    pipLayerDead = true
                    DiaryStore.shared.add(
                        "软件内核小窗自有层重建后 10 秒仍未恢复渲染"
                            + "（当前状态：\(Self.layerStatusText(status))），帧旁路已停用"
                    )
                    return true
                }
            }
        }
        return false
    }

    /// 渲染管线软重建（2.2.18）：不换层对象——桥绑的
    /// 是同一个 AVSampleBufferDisplayLayer（控制器按
    /// 层身份绑定，活动中小窗换层控制器跟不上），只
    /// 重置层内状态：再 flush 一次、换新时间基、清格
    /// 式描述（下一帧重建）、时间线重锚。下一次 tick
    /// 按新管线重新进帧
    private func rebuildRenderPipeline() {
        sampleLayer.flush()
        var created: CMTimebase?
        _ = CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &created
        )
        timebase = created
        sampleLayer.controlTimebase = created
        formatDescription = nil
        formatKey = ""
        timelineBroken = true
        anchored = false
        lastPTS = -1
        lastFramePointer = nil
    }

    /// 采样层状态文案（2.2.13）：恢复结果日记用
    private static func layerStatusText(
        _ status: AVQueuedSampleBufferRenderingStatus
    ) -> String {
        switch status {
        case .unknown: return "未知"
        case .rendering: return "渲染中"
        case .failed: return "失败"
        @unknown default: return "其他（\(status.rawValue)）"
        }
    }

    /// 候选速率与防抖起点（修复轮 24）：见
    /// syncTimebaseRate 的防抖说明
    private var pendingRate: Double?
    private var pendingRateSince: TimeInterval = 0

    /// 时间基速率与播放状态同步：暂停归零、恢复/
    /// 变速按当前播放位置重锚（只挪锚不冲样本——
    /// 已入队样本的 PTS 是绝对流位置，换锚后经新
    /// 时间基映射仍然自洽）。
    /// 速率防抖（修复轮 24）：2.0.7 日记实证播放器
    /// 在 seek 前后会瞬时乱报——0.1 秒内倍速跳
    /// 2.0、isPlaying 落假、位置从 19 跳 34 连成一
    /// 串，旧版每拍照单全收，时间基速率被打成 2.00
    /// 又立刻打成 0.00。候选速率须连续稳定满 0.4
    /// 秒才应用，瞬时乱报到不了时间基；真实暂停/
    /// 变速只迟 0.4 秒生效。注：+2 秒快照里速率稳
    /// 定 1.00 时 possible 照样为假，防抖是卫生修
    /// 复、不冒充主因（round24 诊断定性）
    /// 判据改版（2.2.1 修复线 A）：2.2.0 真机日记
    /// 实证小窗期间内核 isPlaying 会持续误报暂停满
    /// 0.4 秒，旧判据只看它就把时间基归零、帧停摆
    /// 小窗冻住。新判据：用户意图在播（帧源给得出
    /// 引擎暂停意图时以它为准，真暂停意图先行归
    /// 零、不等帧流过期；给不出时退化为只看帧流）
    /// 且内核仍在产帧（isPlaying 为真，或最近 1.0
    /// 秒内有帧成功入队）才保速率；内核停产帧满
    /// 1.0 秒后帧流过期、照常归零（小窗内暂停约
    /// 1.4 秒含防抖延迟生效，可接受）
    private func syncTimebaseRate(
        player: KSMEPlayer, enginePaused: Bool?
    ) {
        let now = CACurrentMediaTime()
        let framesFlowing = lastFrameEnqueuedAt > 0
            && now - lastFrameEnqueuedAt <= 1.0
        let intentPlaying = enginePaused.map { !$0 } ?? true
        let kernelProducing = player.isPlaying || framesFlowing
        let desired = (intentPlaying && kernelProducing)
            ? Double(player.playbackRate) : 0
        // 误报暂停抑制留痕（同一次事件只记一行）：
        // 内核报暂停、帧仍在流、意图在播——本拍靠
        // 帧流保住速率，没让时间基冻住
        let suppressingGlitch = desired > 0
            && !player.isPlaying && framesFlowing
        if suppressingGlitch {
            if !glitchSuppressionLogged {
                glitchSuppressionLogged = true
                DiaryStore.shared.add(
                    "小窗时间基：内核瞬时报暂停但帧仍在流，保持速率不冻结")
            }
        } else {
            glitchSuppressionLogged = false
        }
        if abs(desired - timebaseRate) <= 0.001 {
            pendingRate = nil
            return
        }
        if let pendingRate, abs(pendingRate - desired) <= 0.001 {
            guard now - pendingRateSince >= 0.4 else { return }
            self.pendingRate = nil
            anchor(at: player.currentPlaybackTime, rate: desired)
            if lastLoggedRate != desired {
                lastLoggedRate = desired
                // 速率变更带原因（修复轮 23）：本行把
                // 当拍的 isPlaying/倍速/位置一并记下，
                // 能分清是谁让播放状态先变的
                DiaryStore.shared.add(
                    "软件内核小窗自有层时间基速率"
                        + " → \(String(format: "%.2f", desired))"
                        + "（\(desired > 0 ? "播放" : "暂停")）"
                        + " 触发：旁路节拍同步（防抖确认）"
                        + "（isPlaying=\(player.isPlaying)"
                        + " playbackRate=\(player.playbackRate)"
                        + " 位置 \(String(format: "%.1f", player.currentPlaybackTime))）"
                )
            }
            return
        }
        pendingRate = desired
        pendingRateSince = now
    }

    /// 锚定时间基：锚点流位置 ↔ 此刻主机时钟，速
    /// 率为播放倍速（暂停为 0）
    private func anchor(at position: Double, rate: Double) {
        guard let timebase, position.isFinite else { return }
        let hostTime = CMClockGetTime(CMClockGetHostTimeClock())
        _ = CMTimebaseSetRateAndAnchorTime(
            timebase, rate: rate,
            anchorTime: CMTime(
                seconds: position, preferredTimescale: 600),
            immediateSourceTime: hostTime
        )
        timebaseRate = rate
        anchored = true
    }

    /// 小窗点按播放/暂停的即时锚定（修复轮 35）：系统
    /// 点按经播放代理 setPlaying 到达时直接调用——不
    /// 走帧节拍的 0.4 秒防抖。旧路的问题：暂停后帧流
    /// 停摆，防抖等不到「连续稳定 0.4 秒」的窗口，时
    /// 间基速率停在旧值，系统侧的播放状态与实际对不
    /// 上，点按概率落空（2.1.4 真机报）。点按是明确
    /// 的用户意图，直接按内核当前位置与倍速锚定，并
    /// 把防抖的待定候选清掉，免得它事后又把速率打回
    /// 去；全程留痕，下次真机一验便知
    func applyPiPPlayState(_ playing: Bool) {
        guard let source = frameSourceProvider?() else { return }
        let player = source.player
        let rate = playing ? Double(player.playbackRate) : 0
        pendingRate = nil
        anchor(at: player.currentPlaybackTime, rate: rate)
        lastLoggedRate = rate
        DiaryStore.shared.add(
            "软件内核小窗点按\(playing ? "播放" : "暂停")"
                + "：时间基速率即时锚定为 "
                + "\(String(format: "%.2f", rate))"
                + "（位置 \(String(format: "%.1f", player.currentPlaybackTime))）"
        )
    }

    /// 一帧的入队：格式描述按帧键（宽/高/像素格
    /// 式）建立与缓存；时间线连续性按层时钟与播
    /// 放位置的偏离判定，跳变/seek 冲旧样本重锚；
    /// PTS 取播放器时钟并做单调钳制，时长取相邻
    /// PTS 差；绝不设 DisplayImmediately
    private func enqueueFrame(
        _ pixelBuffer: CVPixelBuffer, player: KSMEPlayer
    ) {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let pixelFormat = CVPixelBufferGetPixelFormatType(
            pixelBuffer)
        let key = "\(width)x\(height)/\(pixelFormat)"
        if key != formatKey {
            if formatDescription != nil {
                // 新一集的帧尺寸与层建成时的格式不同（2.3.0 闪退兜底）：
                // 丢弃旧自有层、按新格式建一只新层——而不是复用旧层 +
                // 让桥重建控制器（复用旧层中途换格式 + 控制器重建正是
                // 2.2.22 第 2/4 集闪退的组合）。旧层随宿主视图一并移除；
                // 新层挂同一宿主、沿用同一时间基；桥见层身份变了才重建
                // 控制器（新层首帧即带格式描述，重建后不再触发格式变化）
                rebuildSampleLayer(
                    previousFormatToken: formatToken,
                    newFormatToken: "\(width)x\(height)"
                )
            }
            var created: CMVideoFormatDescription?
            let status =
                CMVideoFormatDescriptionCreateForImageBuffer(
                    allocator: kCFAllocatorDefault,
                    imageBuffer: pixelBuffer,
                    formatDescriptionOut: &created
                )
            guard status == noErr, let created else {
                DiaryStore.shared.add(
                    "软件内核小窗自有层格式描述建立失败"
                        + "（OSStatus \(status)）"
                )
                return
            }
            formatDescription = created
            formatKey = key
            formatToken = "\(width)x\(height)"
            pixelFormatCode = Self.fourCharCode(pixelFormat)
            sampleLayer.flush()
            timelineBroken = true
            DiaryStore.shared.add(
                "软件内核小窗自有层格式描述建立："
                    + "\(width)x\(height) · 像素格式"
                    + " \(pixelFormatCode)（\(pixelFormat)）"
            )
        }
        guard let formatDescription else { return }
        var position = player.currentPlaybackTime
        guard position.isFinite else { return }
        if position < 0 { position = 0 }
        // 时间线连续性：未锚/帧流中断/层时钟与播放
        // 位置偏离超 1 秒（seek、长缓冲）都冲掉旧样
        // 本重锚——残留旧时间线样本会让新位置的帧被
        // 系统当成历史帧丢弃；0.75~1 秒的漂移只挪
        // 锚不冲样本
        let layerTime = timebase.map {
            CMTimebaseGetTime($0).seconds
        } ?? position
        let drift = abs(position - layerTime)
        if !anchored || timelineBroken || drift > 1.0 {
            let wasAnchored = anchored
            sampleLayer.flush()
            anchor(at: position, rate: timebaseRate)
            timelineBroken = false
            lastPTS = -1
            DiaryStore.shared.add(
                "软件内核小窗自有层时间线"
                    + "\(wasAnchored ? "重锚" : "锚定")"
                    + "：PTS \(String(format: "%.1f", position)) 秒"
            )
        } else if drift > 0.75 {
            anchor(at: position, rate: timebaseRate)
        }
        // PTS 单调钳制：播放器时钟源于音频时钟，相
        // 邻帧位置可能微退，入队时间戳必须递增
        if lastPTS >= 0, position <= lastPTS {
            position = lastPTS + 0.001
        }
        // 时长取相邻 PTS 差（首帧/重锚后无前差，用
        // 1/30 缺省；异常差回落上一帧时长）
        var duration = 1.0 / 30.0
        if lastPTS >= 0 {
            let delta = position - lastPTS
            duration = (delta >= 0.002 && delta <= 0.5)
                ? delta : lastDuration
        }
        if sampleLayer.requiresFlushToResumeDecoding {
            sampleLayer.flush()
            timelineBroken = true
            DiaryStore.shared.add(
                "软件内核小窗自有层要求冲刷恢复解码，已 flush"
            )
            return
        }
        guard sampleLayer.isReadyForMoreMediaData else {
            droppedCount += 1
            lastPTS = position
            lastDuration = duration
            return
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(
                seconds: duration, preferredTimescale: 600),
            presentationTimeStamp: CMTime(
                seconds: position, preferredTimescale: 600),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else {
            droppedCount += 1
            return
        }
        sampleLayer.enqueue(sampleBuffer)
        enqueuedCount += 1
        lastFrameEnqueuedAt = CACurrentMediaTime()
        if !firstEnqueueLogged {
            firstEnqueueLogged = true
            DiaryStore.shared.add(
                "软件内核小窗自有层首帧入队：PTS"
                    + " \(String(format: "%.1f", position)) 秒"
            )
        }
        lastPTS = position
        lastDuration = duration
    }
}

/// 自有采样层的宿主视图（修复轮 22）：layerClass
/// 即 AVSampleBufferDisplayLayer，与内核
/// AVSampleBufferDisplayView 同款承载法；插在渲染
/// 视图最底层，尺寸由 MetalPlayView.didAddSubview
/// 的钉满约束跟随宿主视图
final class SoftwarePiPSampleView: UIView {
    override class var layerClass: AnyClass {
        AVSampleBufferDisplayLayer.self
    }

    var sampleLayer: AVSampleBufferDisplayLayer {
        // swiftlint:disable:next force_cast
        layer as! AVSampleBufferDisplayLayer
    }
}

/// 软件内核（KSPlayer 的 FFmpeg 内核 KSMEPlayer）的
/// 播放表面：只负责出画面与把引擎的控制指令转给内核，
/// 控件层仍是播放页原有的那一套（引擎转发 play/pause/
/// seek/倍速，进度与状态由内核回调写回引擎）。
/// 取流路径（修复轮 7）：远端直链计划由引擎改走本机
/// 回环媒体代理（内核只打开 127.0.0.1，凭据头由代理
/// 在远端侧注入，见 PlaybackEngine.startSoftwareKernel
/// 与 LocalFileServer 的媒体代理）；本地文件、远端
/// 播放列表与代理不可用时的回退仍直连，此时凭据头
/// 经 KSOptions.appendHeader 传给 FFmpeg
/// （formatContext 的 headers 选项）。
///
/// FFmpeg 日志桥（修复轮 8）：KSPlayer 的 MEPlayerItem
/// 首次初始化时已用 av_log_set_callback 把 FFmpeg 的
/// av_log 全量转发进 KSLog（av_log 级别数值与 KSPlayer
/// 的 LogLevel 逐值对齐：error 16 / warning 24 /
/// info 32），出口是 KSOptions.logger（LogHandler
/// 协议，默认写系统日志）与 KSOptions.logLevel
/// （默认 .warning）。本桥把 logger 换成自家实现并
/// 把级别提到 .info：软件内核会话期间，av_log 转发
/// （来源文件固定为 MEPlayerItem.swift）按「FFmpeg：」
/// 前缀进播放调试日记——warning 及以上全量、info
/// 每会话前 100 行封顶、verbose 及以下不收、同类
/// 行折叠计数；KSPlayer 自身的 Swift 日志只收
/// error 及以上（前缀「KSPlayer：」，解码失败多走
/// 这条）。地址按宿主既有口径脱敏（完整地址替换成
/// 类型@主机），单行截断 300 字。
/// 折叠口径（修复轮 9 收紧）：旧版只折叠逐字相同的
/// 连续行，而 build 8 真机的 NAL 错误每条数字都不同
/// （「Invalid NAL unit size (1489824395 > 407)」）、
/// 还两类交替出现，折叠完全失效、把 500 条日记环
/// 刷爆并挤掉关键行。新版按「数字归一化后的文本」
/// 认同类：同类只落首条，其余计数，计数在下一条
/// 不同日志落盘前、会话结束时、以及冲到
/// 100/1000/10000 时各补一行汇总。
final class FFmpegDiaryLogHandler: LogHandler {
    static let shared = FFmpegDiaryLogHandler()

    private let lock = NSLock()
    private var sessionActive = false
    private var infoForwarded = 0
    /// 已落盘过的折叠键（前缀 + 数字归一化文本）
    private var writtenFoldKeys: Set<String> = []
    /// 折叠键 → 被压住的重复次数
    private var foldCounts: [String: Int] = [:]
    /// 折叠键 → 首条的前缀与原文（汇总行引用）
    private var foldHeads: [String: (prefix: String, sample: String)] = [:]
    /// 硬解会话失效类错误累计（本会话，2.2.13，缺陷
    /// 4）：供引擎卡顿定性查询（decodeErrorCount）——
    /// 此前折叠计数只是落盘节流的私有状态，引擎无从
    /// 得知解码面正在发生什么（首帧看门狗注释里已注
    /// 明此限制）
    private var hardwareDecodeErrorCount = 0
    /// 本会话 FFmpeg http 类日志行数与末行分类
    /// （227 官方源取证）：info 封顶与折叠会把传
    /// 输行压没，计数在节流之前做，引擎终局时
    /// 一行报清「FFmpeg 自己 http 到底走到了
    /// 哪一步」。末行只留分类，原文不另存
    private var httpLineCount = 0
    private var lastHttpLineClass = "无"
    private static let infoLimit = 100

    /// http 日志汇总（227）：行数 + 末行分类
    var httpLogSummary: String {
        lock.lock()
        defer { lock.unlock() }
        return "FFmpeg http日志 \(httpLineCount) 行"
            + " · 末行分类=\(lastHttpLineClass)"
    }

    private static func httpLineClass(
        _ lower: String
    ) -> String? {
        if lower.contains("opening '")
            || lower.contains("opening \"") {
            return "opening打开"
        }
        if lower.contains("http error")
            || lower.contains("server returned") {
            return "HTTP错误"
        }
        if lower.contains("redirect") {
            return "重定向"
        }
        if lower.contains("tls")
            || lower.contains("ssl")
            || lower.contains("certificate") {
            return "TLS"
        }
        if lower.contains("connection")
            || lower.contains("tcp")
            || lower.contains("timed out")
            || lower.contains("timeout") {
            return "连接"
        }
        if lower.contains("seek")
            || lower.contains("range") {
            return "seek/Range"
        }
        if lower.contains("moov")
            || lower.contains("invalid data")
            || lower.contains("could not find codec") {
            return "解封装"
        }
        if lower.contains("http") { return "http其他" }
        return nil
    }

    /// 硬解错误计数查询（2.2.13）：锁内读，引擎卡顿
    /// 定性用（见 PlaybackEngine.handleSoftwareStall）
    var decodeErrorCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return hardwareDecodeErrorCount
    }

    private init() {}

    /// 安装（幂等）：首次切软件内核时调用
    static func install() {
        KSOptions.logger = shared
        KSOptions.logLevel = .info
    }

    func beginSession() {
        lock.lock()
        flushFoldsLocked()
        sessionActive = true
        infoForwarded = 0
        hardwareDecodeErrorCount = 0
        httpLineCount = 0
        lastHttpLineClass = "无"
        writtenFoldKeys.removeAll()
        foldHeads.removeAll()
        lock.unlock()
    }

    func endSession() {
        lock.lock()
        flushFoldsLocked()
        sessionActive = false
        writtenFoldKeys.removeAll()
        foldHeads.removeAll()
        lock.unlock()
    }

    func log(
        level: LogLevel, message: CustomStringConvertible,
        file: String, function: String, line: UInt
    ) {
        // av_log 转发的调用点固定在 MEPlayerItem.swift
        // 的 av_log_set_callback 里；其余文件是
        // KSPlayer 自身的 Swift 日志
        let isFFmpeg = file == "MEPlayerItem.swift"
        let prefix: String
        if isFFmpeg {
            prefix = level.rawValue <= LogLevel.error.rawValue
                ? "FFmpeg(\(level.description))" : "FFmpeg"
        } else {
            guard level.rawValue <= LogLevel.error.rawValue else { return }
            prefix = "KSPlayer(\(level.description))"
        }
        lock.lock()
        defer { lock.unlock() }
        guard sessionActive else { return }
        // http 行计数在 info 封顶/折叠之前（227）
        if isFFmpeg,
           let lineClass = Self.httpLineClass(
               message.description.lowercased()) {
            httpLineCount += 1
            lastHttpLineClass = lineClass
        }
        if isFFmpeg {
            if level == .info {
                guard infoForwarded < Self.infoLimit else { return }
                infoForwarded += 1
            } else if level.rawValue > LogLevel.info.rawValue {
                return // verbose/debug/trace 不收
            }
        }
        var text = message.description
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        text = PlaybackEngine.sanitizeDiagnosticText(text)
            .replacingOccurrences(of: "\n", with: " ")
        if text.count > 300 {
            text = String(text.prefix(300)) + "…"
        }
        // 硬解错误计数（2.2.13，缺陷 4）：三类硬解会
        // 话失效签名（-12903 invalid session /
        // -17694 输出缓冲为空）在折叠前计数——被折叠
        // 的重复行同样计入，风暴量级才真实
        if isFFmpeg {
            let decodeSignature = text.contains("Failed to decode frame")
                || text.contains("hardware accelerator failed")
                || text.contains("output image buffer is null")
                || text.contains("Could not find ref with POC")
                || text.contains("vt decoder output null")
                || text.contains("Error submitting packet to decoder")
            if decodeSignature {
                hardwareDecodeErrorCount += 1
            }
        }
        // 同类折叠（修复轮 9）：数字归一化后同键的行
        // 只落首条，其余计数——NAL 类错误每条数字都
        // 不同、逐字折叠对它无效
        let foldKey = "\(prefix)|\(Self.foldKeyText(text))"
        if writtenFoldKeys.contains(foldKey) {
            let count = (foldCounts[foldKey] ?? 0) + 1
            foldCounts[foldKey] = count
            if count == 100 || count == 1000 || count == 10000 {
                writeFoldSummaryLocked(key: foldKey, count: count)
                foldCounts[foldKey] = 0
            }
            return
        }
        flushFoldsLocked()
        writtenFoldKeys.insert(foldKey)
        foldHeads[foldKey] = (prefix, text)
        DiaryStore.shared.add("\(prefix)：\(text)")
    }

    /// 折叠键文本：连续数字串归一成一个 #，其余原样
    private static func foldKeyText(_ text: String) -> String {
        var result = ""
        var inDigits = false
        for character in text {
            if character.isNumber {
                if !inDigits { result.append("#") }
                inDigits = true
            } else {
                result.append(character)
                inDigits = false
            }
        }
        return result
    }

    /// 一条折叠汇总（须持锁调用）：前缀 + 次数 + 首条原文
    private func writeFoldSummaryLocked(key: String, count: Int) {
        guard let head = foldHeads[key] else { return }
        var sample = head.sample
        if sample.count > 120 {
            sample = String(sample.prefix(120)) + "…"
        }
        DiaryStore.shared.add(
            "\(head.prefix)：（同类日志重复 \(count) 次，已折叠，首条：\(sample)）"
        )
    }

    /// 把所有待汇总的折叠计数落盘（须持锁调用）
    private func flushFoldsLocked() {
        for key in foldCounts.keys.sorted() {
            guard let count = foldCounts[key], count > 0 else { continue }
            writeFoldSummaryLocked(key: key, count: count)
        }
        foldCounts.removeAll()
    }
}

/// 挂载链（修复轮 6 审计，KSPlayer 2.3.4 源码核实）：
/// KSMEPlayer 在 init 里就建好 videoOutput
/// （默认 MetalPlayView），player.view 即它；本 App
/// 强制 firstPlayerType = KSMEPlayer 且 secondPlayerType
/// = nil，player 实例不中途更换，渲染视图恒为同一
/// MetalPlayView。旧版 host() 只用 frame + autoresizing
/// 挂一次、无约束、无入窗复核，也没有任何「帧真的
/// 渲染了」的证据——1.4 真机出现解码时钟在走、画面
/// 全黑而日记记「播成功」。本轮改：约束钉满容器、
/// 入窗时复核挂载、首帧以 MetalPlayView.pixelBuffer
/// 非空为证（public private(set)，拿到解码帧才置位），
/// 视图状态（window/frame/hidden/父链）进日记取证。
struct SoftwarePlayerSurface: UIViewRepresentable {
    let request: PlaybackRequest
    let engine: PlaybackEngine
    let fit: VideoFitMode
    let muted: Bool
    /// 小窗桥（小窗规则）：只有播放界面传桥；推荐流
    /// 等非播放界面传 nil——不建 PiP 控制器、不跑帧
    /// 旁路，退后台绝不自动进小窗
    let pipBridge: SoftwarePiPBridge?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> SoftwarePlayerContainerView {
        let container = SoftwarePlayerContainerView()
        context.coordinator.attach(
            container: container, request: request,
            engine: engine, fit: fit, muted: muted,
            pipBridge: pipBridge
        )
        return container
    }

    func updateUIView(_ container: SoftwarePlayerContainerView, context: Context) {
        // build263：muted 变化必须下发软件层，旧版
        // 只在 attach 落一次、update 忽略 prop，
        // 影子静音后解静音到不了软件内核整段无声
        context.coordinator.update(
            request: request, fit: fit, muted: muted)
    }

    static func dismantleUIView(
        _ container: SoftwarePlayerContainerView, coordinator: Coordinator
    ) {
        coordinator.teardown()
    }

    private static func makeOptions(
        for request: PlaybackRequest, isShadow: Bool = false
    ) -> KSOptions {
        let options = KSOptions()
        // 帧供给通路显式钉死（修复轮 17）：软件小窗的
        // 采样缓冲层靠内核逐帧把解码帧 enqueue 进
        // displayLayer，这只在 KSOptions.isUseDisplayLayer()
        // 为真时发生（MetalPlayView.draw 的分发条件）。
        // KSPlayer 2.3.4 源码核实：isUseDisplayLayer 不是
        // 可写属性、是 open 方法，定义即 `display == .plane`
        // （KSOptions.swift:256-258），display 默认 .plane
        // （同文件 :77）。轮 16 README 的「默认成立」结论
        // 虽与源码一致，但本 App 从未显式设置过 display，
        // 全局默认一旦被改动这条通路会静默关闭；这里在
        // 每请求的选项上显式置 .plane 钉死
        options.display = .plane
        // 软解兜底（2.2.18）：链内解码停滞重建耗尽后改
        // FFmpeg 软解。KSPlayer KSOptions.hardwareDecode
        // 是每实例可写属性（KSPlayer 2.3.4 源码核实：
        // AVFFmpegExtension 里 hardwareDecode 为真才挂
        // VideoToolbox 硬解上下文，为假走纯软解）；只关
        // 本次打开的实例，不动全局默认
        if request.forceSoftwareDecode {
            options.hardwareDecode = false
        }
        // 缓冲定参（修复轮 23 起、轮 25/26 收口，
        // KSPlayer 2.3.4 KSOptions 源码核实默认值：
        // 起播阈值 preferredForwardBufferDuration
        // 3.0 秒、缓冲上限 maxBufferDuration 30.0
        // 秒）：起播阈值即起播等待（playable() 要求
        // 已加载时长达阈值才判可播）——轮 23 馈流先
        // 降到 1.5、轮 25 降到 1.0，轮 26 起播放页
        // 同口径；修复轮 26 起播阈值全场统一 1.0 秒
        // ——播放页此前没覆盖、吃 KSPlayer 默认 3.0
        // 秒，切集时封面卡要等满 3 秒缓冲才交接
        // （2.0.9 真机「切集一点都不流畅」的主因
        // 之一）
        // 夜班精简（内存）：缓冲上限按场景分流，对
        // 齐安卓 Kernel.kt 已真机验证口径——推荐流
        // 同时活着多引擎（当前条+影子），全场 60 秒
        // 深缓冲时影子暂停也照样囤到上限，峰值数十
        // MB 还与当前条抢带宽；馈流条目本就短，20
        // 秒足够兜抖动，影子待命再降到 10 秒（接管
        // 后本层即主层，深缓冲靠后续自然续拉补上，
        // 起播阈值不变、不影响切集交接）。全屏播放
        // 页保持 60 秒深缓冲兜后半集抖动
        options.preferredForwardBufferDuration = 1.0
        if isShadow {
            options.maxBufferDuration = 10
        } else if request.isFeedContext {
            options.maxBufferDuration = 20
        } else {
            options.maxBufferDuration = 60
        }
        // 凭据头（Referer/User-Agent/Cookie 等）整体透传
        options.appendHeader(request.headers)
        // 计划自带 CENC 密钥（修复轮 10）：经 KSPlayer
        // 的 formatContextOptions 进 avformat_open_input
        // 的选项字典，即 FFmpeg mov 解复用器的标准
        // decryption_key 选项——与老版 mpv 的
        // demuxer-lavf-o decryption_key= 同一口子。
        // 红线：值只进选项字典，绝不进日记/失败页
        if !request.decryptionKeyHex.isEmpty {
            options.formatContextOptions["decryption_key"] = request.decryptionKeyHex
        }
        // 打开提速（优化轮 ③）：FFmpeg 默认探测上限
        // probesize 5MB / analyzeduration 5 秒，慢 CDN
        // 上光探测就耗数秒、还排在变体门控之后串行发
        // 生。压到 2MB / 2 秒：短剧流的流信息在文件
        // 头部足够判定，moov 定位不受 probesize 约束
        // IP 字面量 https 证书放行（网飞猫配套）：
        // 直链 https://IP:端口 证书与 IP 对不上，
        // FFmpeg 默认校验必拒，桌面实测须
        // -tls_verify 0；只对 IP 主机下发，域名
        // 主机照常校验。回环代理路由的请求地址是
        // 127.0.0.1 http，不命中本条、由代理侧
        // IPLiteralTLS 放行远端
        if IPLiteralTLS.isIPLiteralHTTPS(request.url) {
            options.formatContextOptions["tls_verify"] = "0"
            // seek 无感（网飞猫长片）：FFmpeg 默认每分片
            // 新建连接，seek 后首分片要重走 TCP+TLS 全
            // 程串行；持久连接复用 + 断线重连（上限
            // 2 秒不掩盖死链），rw_timeout 15 秒防单段
            // 挂死拖住 seek。与 tls_verify 同门控，只
            // 对 IP 直链下发，域名源行为不变
            options.formatContextOptions["multiple_requests"] = "1"
            options.formatContextOptions["reconnect"] = "1"
            options.formatContextOptions["reconnect_streamed"] = "1"
            options.formatContextOptions["reconnect_delay_max"] = "2"
            options.formatContextOptions["rw_timeout"] = "15000000"
        }
        options.formatContextOptions["probesize"] = "2097152"
        options.formatContextOptions["analyzeduration"] = "2000000"
        if request.startPosition > 0 {
            options.startPlayTime = request.startPosition
        }
        // 锁屏/控制中心远程控制不由内核抢（与系统内核
        // 路径行为一致：本 App 未接远程控制）
        options.registerRemoteControll = false
        return options
    }

    final class Coordinator: NSObject, KSPlayerLayerDelegate, SoftwareKernelControlling {
        private var layer: KSPlayerLayer?
        private weak var container: SoftwarePlayerContainerView?
        private weak var engine: PlaybackEngine?
        private var currentURL: URL?
        /// 当前层打开参数（同 URL 重开判定）：force 变化
        /// 或 startPosition 差 >0.5 时即使 URL 没变也要
        /// layer.set 重开，微小位置差不频繁重开
        private var currentForceSoftwareDecode: Bool?
        private var currentStartPosition: Double = 0
        private var finished = false
        /// 拆除已执行（修复轮 15，候选 2）：拆除单次化
        /// 守门，且 delegate 回调凭它断开回写通道
        private var tornDown = false
        /// 拆除已延迟到小窗关闭（修复轮 15，候选 1）：
        /// 延迟期间 delegate 回调同样断开回写通道
        private var deferredTeardown = false
        /// 首帧证据已报（每段内容一次，换址重置）
        private var firstFrameReported = false
        /// 流信息已报（修复轮 8，每段内容一次，换址重置）
        private var trackInfoReported = false
        /// state .error 先于 finish(error) 到达（KSPlayerLayer
        /// 先置 state 再发 finish）：先到的 .error 不抢报，
        /// 留 0.5 秒等带真错误的 finish，超时才报笼统文案
        private var pendingErrorWork: DispatchWorkItem?
        /// 轨道延迟重报（2.3.5，Q2/Q3）：内嵌字幕轨可
        /// 能晚于 readyToPlay 才出现（KSPlayer 自家 UI
        /// 同样在就绪 1 秒后再取一次），就绪时排一次
        /// 延迟重报补漏；换集/拆除时取消
        private var trackReportWork: DispatchWorkItem?
        /// 切速时钟重对齐防抖（2.4.0 音画同步）
        private var rateRealignWork: DispatchWorkItem?
        /// EQ 缓存（2.3.5，Q1）：kernelSetVideoEQ 下
        /// 发的值，换选项（换集重开 / 影子预开 / 影子
        /// 接管）时重打——makeOptions 每请求新建
        /// KSOptions，滤镜串不随层走
        private var eqBrightness = 0
        private var eqContrast = 0
        private var eqSaturation = 0
        /// 当前字幕浮层内容（2.3.5，Q2）：进度回调约
        /// 10 次/秒轮询，只在文本/图变化时才动视图，
        /// 不每 tick 重设
        private var lastSubtitleText: String?
        private var lastSubtitleImage: UIImage?
        private var windowAttachLogged = false
        /// 容器离窗取证节流（2.3.3，问题 2）：离窗
        /// 回调每次进出窗都可能触发，同一 coordinator
        /// 10 秒内只记一行，防日记刷爆
        private var lastDetachedLogAt = Date.distantPast
        /// 暂停指令来源标记（修复轮 7）：引擎经
        /// kernelPause 下达的暂停置位，内核状态回调
        /// 报 paused 时消费——区分「App 指令暂停」与
        /// 「内核自身触发的 paused」（build 6 真机出现
        /// 状态自行变 paused 而触发者不明）
        private var appCommandedPause = false
        /// 内核自暂停自愈（2.2.4 线 A）：非 App 指令的
        /// paused 且引擎意图在播时回发播放（系统内核有
        /// KVO 自愈、软件内核原先缺这一条，退后台几秒
        /// 回来就永久暂停）。防自旋：以自愈时的位置为
        /// 锚，进度越过锚点 0.25 秒或首帧到达才算自愈
        /// 生效、计数清零；连续 3 次无推进就停手，交
        /// 引擎既有卡顿看门狗/失败路径，不在此另造失败
        private var selfPauseHealCount = 0
        private var selfPauseHealAnchor: Double?
        private var selfPauseHealGaveUp = false
        /// 最近一次进度回调的位置（自愈锚点取此值）
        private var lastProgressTime: Double = 0
        /// 软件内核小窗桥（修复轮 11 建桥，轮 13 改为
        /// 桥自建控制器，见 SoftwarePiPBridge 类头注释）
        private weak var pipBridge: SoftwarePiPBridge?
        /// 小窗自有采样层帧旁路（修复轮 22）：attach
        /// 时随会话建立、teardownNow 时停；小窗进行
        /// 中退出页面走延迟拆除时它随 coordinator 被
        /// 桥续命，帧供给不中断
        private var pipTap: SoftwarePiPFrameTap?
        /// 软件内核单实例登记（优化轮 ⑥）：全 App 同
        /// 一时刻只许一个软件内核会话存活发声。新会话
        /// attach 时若登记着已成孤儿的旧会话（小窗延
        /// 迟拆除遗留 / 引擎已释放 / 控制权已易主），
        /// 先同步关停它再建新层——双声音的根源就是旧
        /// 实例没停干净、新实例又开口
        private static weak var liveCoordinator: Coordinator?
        /// 切集影子预开（2.2.6 线 2）：为下一集预开
        /// 的待命层——与主层同处一个 coordinator（层
        /// 对象可在接管时直接提升为主层，不必换表
        /// 面）；其 delegate 回调按层身份分流，只更新
        /// 影子就绪记账，绝不写引擎播放状态；打开失
        /// 败只通知引擎清影子账，不进正式失败/恢复链
        private var shadowLayer: KSPlayerLayer?
        private var shadowRequest: PlaybackRequest?
        private var shadowReadyToPlay = false
        private var shadowFirstFrameSeen = false
        private var shadowSettled = false
        /// 影子状态落记去重（2.2.7 修复 4）：影子层
        /// 状态回调带「切集影子层：」独立前缀进日
        /// 记，与主层状态行区分；同名连发只记一次
        /// （与引擎主层状态去重同口径）
        private var shadowLastStateName: String?
        /// 已释放影子层的弱引用墓碑：它迟到的
        /// delegate 回调凭此识别并丢弃，不许落进主层
        /// 处理路径（释放时主层可能正在正常播放）
        private weak var retiredShadowLayer: KSPlayerLayer?

        func attach(
            container: SoftwarePlayerContainerView, request: PlaybackRequest,
            engine: PlaybackEngine, fit: VideoFitMode, muted: Bool,
            pipBridge: SoftwarePiPBridge?
        ) {
            self.container = container
            self.engine = engine
            self.pipBridge = pipBridge
            // 小窗活动状态转引擎（优化轮 ⑦）：开启暂
            // 停卡死判定、关闭重置恢复基线
            pipBridge?.onActivityChanged = { [weak self] active in
                self?.engine?.noteSoftwarePiPActivity(active)
            }
            // 小窗内用户播停同步引擎意图（181）
            pipBridge?.onUserPlayStateChanged = { [weak self] playing in
                self?.engine?.noteExternalUserPlayState(playing)
            }
            pipBridge?.deferredTeardownHandler = { [weak self] in
                self?.teardownNow()
            }
            // 延迟拆除期间的强持有（修复轮 15，候选 1）：
            // 桥被 PlaybackKeepAlive 托管续命时，coordinator
            // 随桥活到 teardownNow 执行完
            pipBridge?.deferredTeardownOwner = self
            container.onWindowAttached = { [weak self] in
                guard let self else { return }
                // 入窗复核：渲染视图必须在容器里且被约束
                // 钉满；不在就补挂，并把视图状态记进日记
                if let view = self.layer?.player.view {
                    self.container?.host(view)
                }
                // 采样层入树/尺寸先复核（修复轮 21，条目
                // 0(b)），再催桥核对小窗源（修复轮 13：入
                // 窗这一刻正是源就绪的时刻，立即核对一次）
                self.syncPiPLayerLayout()
                self.pipBridge?.refreshController()
                if !self.windowAttachLogged {
                    self.windowAttachLogged = true
                    DiaryStore.shared.add(
                        "软件视图已入窗（\(self.kernelViewStateDescription())）"
                    )
                }
            }
            // 离窗回调（2.3.3，问题 2）：容器脱离 window
            // 时请 coordinator 甄别并处理，见
            // noteContainerDetached
            container.onWindowDetached = { [weak self] in
                self?.noteContainerDetached()
            }
            guard let url = request.url else { return }
            // 单实例纪律（优化轮 ⑥ + 2.3.0 症状 3）：登记
            // 在册的旧会话若已成孤儿（延迟拆除中 / 引擎
            // 已释放 / 控制权已易主），先同步关停再建新
            // 层；同引擎旧会话也一样——点小窗回 App 时
            // SwiftUI 可能先建新表面、后拆旧表面，新
            // attach 那一刻旧 coordinator 仍是「正常服
            // 务」，旧守门放过就两层并存、双画面双音频
            // （#76：0.2 秒内两个采样层先后启动）。不同
            // 引擎的旧会话（推荐流相邻条目）仍不动
            if let previous = Self.liveCoordinator, previous !== self,
               !previous.tornDown,
               previous.deferredTeardown || previous.engine == nil
                || previous.engine?.softwareControl !== previous
                || previous.engine === engine {
                previous.forceStopForReplacement()
            }
            Self.liveCoordinator = self
            // 强制 FFmpeg 内核：不让 KSPlayerLayer 先试
            // 它自带的 AVPlayer 实现（那正是拒收这类
            // 格式的内核），也不启用它的二线自动切换，
            // 失败统一回引擎走双内核路由
            KSOptions.firstPlayerType = KSMEPlayer.self
            KSOptions.secondPlayerType = nil
            // 开流前 EQ 落选项（2.3.5，Q1）：makeOptions
            // 刚建的选项按缓存 EQ 决定解码方式与滤镜
            // 串，见 applyEQToOptions。先从引擎同步一
            // 次——用户在系统内核下拖过滑杆、再切软件
            // 内核时协调器缓存还是冷的。注意：attach
            // 的 engine 形参本身就是非空引擎（self.engine
            // 在上面刚赋过值），不可再 if let 解包
            let eq = engine.currentEQ
            eqBrightness = eq.brightness
            eqContrast = eq.contrast
            eqSaturation = eq.saturation
            let layerOptions = SoftwarePlayerSurface.makeOptions(for: request)
            applyEQToOptions(layerOptions)
            // attach 按引擎意图起播：离开推荐流闸门
            // 已暂停时表面重建/重挂不许复活播放
            //（旧版恒 isAutoPlay，离窗重建与闸门暂
            // 停竞态时暂停后又自己播起来）
            let layer = KSPlayerLayer(
                url: url,
                isAutoPlay: !engine.isPaused
                    || engine.feedShadowPreheatNeedsFrame,
                options: layerOptions,
                delegate: self
            )
            self.layer = layer
            if engine.isPaused,
               !engine.feedShadowPreheatNeedsFrame {
                kernelPause()
            }
            currentURL = url
            currentForceSoftwareDecode = request.forceSoftwareDecode
            currentStartPosition = request.startPosition
            finished = false
            firstFrameReported = false
            trackInfoReported = false
            resetSelfPauseHeal()
            lastProgressTime = 0
            // 小窗自有采样层帧旁路（修复轮 22）：不再
            // 借内核 displayLayer（其入队时间线被内核
            // 写死成零 PTS + DisplayImmediately，见
            // SoftwarePiPFrameTap 类头注释）——旁路在
            // 内核渲染节拍上把当前帧按播放器时钟打时
            // 间戳喂进 App 自有采样层，桥改绑自有层。
            // 旁路随会话建立，帧源现取现用（内核换渲
            // 染视图时旁路在节拍里自行跟随）
            // 无小窗桥（推荐流等非播放界面）不建帧旁路：
            // 旁路只为小窗供帧，流内跑它纯耗电耗帧
            pipTap?.stop()
            pipTap = nil
            if pipBridge != nil {
            let pipTap = SoftwarePiPFrameTap()
            pipTap.frameSourceProvider = { [weak self] in
                guard let self,
                      let mePlayer = self.layer?.player as? KSMEPlayer,
                      let output = mePlayer.videoOutput
                else { return nil }
                return (hostView: output, output: output,
                        player: mePlayer,
                        enginePaused: self.engine?.isPaused)
            }
            pipTap.fullRateProvider = { [weak self] in
                guard let self else { return true }
                return self.pipBridge?.isActiveOrStarting == true
                    || UIApplication.shared.applicationState != .active
            }
            self.pipTap = pipTap
            pipTap.start()
            // 小窗桥的小窗源（修复轮 13 设立，轮 22 改
            // 绑自有层）：桥自建控制器需要自有采样层、
            // 帧旁路与内核本体；容器未入窗时返回 nil、
            // 桥不建控制器（桥弱持有 coordinator 的
            // layer，不成环）。修复轮 18：就绪判据改用
            // 本 App 容器的入窗状态——旧判据
            // kernelIsPresented 查的是内核渲染视图
            // （MetalPlayView）的 window/frame，2.0.1
            // 真机健康播放时心跳仍报「未上屏」，拿它
            // 当门槛会让桥在关键时刻取不到新源。容器
            // 是 SwiftUI 真正摆上屏的那只视图，它的入
            // 窗状态才是可靠信号；自有层是否在吃帧由
            // 桥的采样层健康行单独取证（noteLayerHealth）
            pipBridge?.sourceProvider = { [weak self] in
                guard let self,
                      let mePlayer = self.layer?.player as? KSMEPlayer,
                      let pipTap = self.pipTap,
                      self.container?.window != nil
                else { return nil }
                return (layer: pipTap.sampleLayer,
                        player: mePlayer, tap: pipTap)
            }
            }
            container.host(layer.player.view)
            // 渲染视图底色透明（修复轮 18）：竖屏播横屏
            // 视频时上下空白区要透出播放页垫的封面模糊
            // 背景；采样层通路下空白区本就不画东西，底
            // 色不透明只会把背景挡成黑。无模糊背景时
            // 页面底仍是黑，观感不变
            layer.player.view?.backgroundColor = .clear
            // 画面比例落容器帧（2.3.5，Q4）：渲染视图
            // 不再靠三档 contentMode 近似，帧由容器按
            // 系统侧同一公式算，视图内拉伸填满
            applyFit(fit)
            // build263：attach 以引擎现值为准
            // （desiredMuted，影子期为临时静音
            // effectiveMuted），不吃 body 求值时
            // 可能已陈旧的 muted prop
            layer.player.isMuted = engine.effectiveMuted
            layer.player.playbackRate = engine.playbackRate
            engine.softwareControl = self
            // 解码表面已挂上（2.3.3，问题 1）：影子预开
            // 离屏时看门狗悬停不计超时，表面出现后计
            // 时从此刻重算（重武装看门狗 + 30 秒兜底）
            engine.noteSoftwareSurfaceAttached()
            attachPiPController()
        }

        /// 催小窗桥核对小窗源（修复轮 13）：桥自建
        /// 控制器，源未上屏时核对是无操作；attach 时
        /// 与就绪时各催一次，之后的核对由入窗回调与
        /// 状态/进度回调里的 refreshController 驱动
        private func attachPiPController() {
            pipBridge?.refreshController()
        }

        /// 采样层入树/尺寸复核（修复轮 21，条目 0(b)）：
        /// 小窗的内容源层若不在窗口图层树里、或 bounds
        /// 为零，系统对 possible 的评估终生不翻真——而
        /// 层状态 rendering 只证明渲染器在吃帧，不证明
        /// 层挂在树上。入窗与每次状态回调时核对：层没
        /// 父层就挂到渲染视图的图层上（同帧同源，挂上
        /// 后它显示的正是内核在喂的画面），尺寸与宿主
        /// bounds 不一致就同步。已入树时只同步尺寸，
        /// 不动内核既有布局；每次真动手都落日记取证
        private func syncPiPLayerLayout() {
            // 无小窗桥不挂采样层（小窗规则：非播放界面
            // 不为小窗做任何准备）
            guard pipBridge != nil,
                  let mePlayer = layer?.player as? KSMEPlayer,
                  let displayLayer = mePlayer.videoOutput?.displayLayer,
                  let hostView = layer?.player.view
            else { return }
            if displayLayer.superlayer == nil {
                hostView.layer.addSublayer(displayLayer)
                DiaryStore.shared.add(
                    "软件内核小窗：采样层原本不在图层树，"
                        + "已挂到渲染视图图层（宿主"
                        + " \(Int(hostView.bounds.width))"
                        + "×\(Int(hostView.bounds.height))）"
                )
            }
            let hostBounds = hostView.bounds
            if hostBounds.width > 0, hostBounds.height > 0,
               displayLayer.frame != hostBounds {
                displayLayer.frame = hostBounds
            }
        }

        func update(
            request: PlaybackRequest, fit: VideoFitMode,
            muted: Bool
        ) {
            guard let layer else { return }
            applyFit(fit)
            // build263：静音 prop 变化即时下发主层
            // （影子层恒静音不动，接管时按
            // desiredMuted 对齐，见 adoptShadow）
            if layer.player.isMuted != muted {
                layer.player.isMuted = muted
            }
            // 同 URL 重开不被吞：url/force 任一变化、或
            // startPosition 差 >0.5 即重开（小窗回 App
            // 同址续播、软解阶梯同址重开都走这里）
            let urlChanged = request.url != nil
                && request.url != currentURL
            let forceChanged = currentForceSoftwareDecode != nil
                && request.forceSoftwareDecode
                    != currentForceSoftwareDecode
            let startChanged = abs(
                request.startPosition - currentStartPosition
            ) > 0.5
            if let url = request.url,
               urlChanged || forceChanged || startChanged {
                // 切集影子接管（2.2.6 线 2）：新地址正
                // 是影子预开的那一集且已首帧就绪——提
                // 升影子层为主层，跳过下面的重开；目
                // 标不是影子那一集时影子先作废再走原路
                if urlChanged, !forceChanged,
                   adoptShadowIfMatching(url: url, fit: fit) {
                    return
                }
                if shadowLayer != nil {
                    kernelReleaseShadow()
                    engine?.noteShadowSurfaceGone(
                        reason: "切集目标变更"
                    )
                }
                currentURL = url
                currentForceSoftwareDecode =
                    request.forceSoftwareDecode
                currentStartPosition = request.startPosition
                finished = false
                firstFrameReported = false
                trackInfoReported = false
                resetSelfPauseHeal()
                lastProgressTime = 0
                pendingErrorWork?.cancel()
                trackReportWork?.cancel()
                // 换集重开用新选项（2.3.5，Q1）：同
                // attach，缓存 EQ 在开流前落选项
                let setOptions = SoftwarePlayerSurface.makeOptions(for: request)
                applyEQToOptions(setOptions)
                layer.set(url: url, options: setOptions)
                // 换集：自有层时间线作废待重锚（修复轮 22）
                pipTap?.resetTimeline()
                container?.host(layer.player.view)
            }
        }

        /// 影子接管（2.2.6 线 2）：影子层已就绪且新
        /// 地址正是它预开的那一集时，把它提升为主
        /// 层——旧主层即时关停（单实例纪律，不许叠
        /// 声）、影子视图转正挂回容器、静音/倍速按引
        /// 擎当前口径对齐；小窗帧旁路与小窗源都按
        /// self.layer 现取，接管后自动跟随新主层。
        /// 首帧证据与就绪直接回告引擎（帧已待命），
        /// 正式播放由引擎随后的 play 指令驱动
        private func adoptShadowIfMatching(
            url: URL, fit: VideoFitMode
        ) -> Bool {
            guard let shadow = shadowLayer, shadowSettled,
                  shadowRequest?.url == url,
                  let container else { return false }
            // 影子待命缓冲上限只有 10 秒（makeOptions
            // isShadow 分流），转正后须按场景恢复主层
            // 口径：馈流 20 秒、全屏 60 秒，否则整集
            // 抗抖动被砍（夜班精简核验修复）
            shadow.options.maxBufferDuration =
                shadowRequest?.isFeedContext == true ? 20 : 60
            let oldLayer = layer
            oldLayer?.player.view?.removeFromSuperview()
            oldLayer?.stop()
            currentForceSoftwareDecode =
                shadowRequest?.forceSoftwareDecode
            currentStartPosition =
                shadowRequest?.startPosition ?? 0
            shadowLayer = nil
            shadowRequest = nil
            layer = shadow
            currentURL = url
            finished = false
            firstFrameReported = true
            trackInfoReported = false
            resetSelfPauseHeal()
            lastProgressTime = 0
            pendingErrorWork?.cancel()
            if let view = shadow.player.view {
                view.alpha = 1
                view.isUserInteractionEnabled = true
                container.host(view)
            }
            // 影子转正：比例落容器帧（2.3.5，Q4），EQ
            // 随层走——预开时已按缓存落选项，这里只补
            // 一次 live 滤镜串，防预开后用户又拖过滑杆
            applyFit(fit)
            applyCachedEQ(to: shadow)
            // build263：影子转正按正式意图
            // desiredMuted 对齐（applySwitched 已按
            // startMuted 复位），不读可能被临时
            // 静音污染的 player.isMuted
            shadow.player.isMuted = engine?.desiredMuted ?? false
            if let engine {
                shadow.player.playbackRate = engine.playbackRate
            }
            pipTap?.resetTimeline()
            syncPiPLayerLayout()
            pipBridge?.refreshController()
            reportTrackInfoIfNeeded(layer: shadow)
            engine?.noteShadowAdopted()
            engine?.noteSoftwareFirstFrame()
            engine?.noteSoftwareReady()
            // 影子冻在首帧是暂停态：正式打开靠
            // isAutoPlay 自行起播，接管层须按引擎意
            // 图补这一步——意图在播当场恢复播放，意
            // 图暂停保持冻住（与装载口径一致）
            if let engine, !engine.isPaused {
                shadow.player.play()
            }
            return true
        }

        /// 孤儿会话替换关停（优化轮 ⑥）：小窗在播先停
        /// 小窗（其 didStop 回调会再走一遍延迟拆除，
        /// tornDown 守门保证单次），随后即时拆除——
        /// stop 同步执行，新会话 attach 完成时旧会话
        /// 必已静音
        func forceStopForReplacement() {
            DiaryStore.shared.add(
                "软件内核单实例纪律：新会话开启，同步关停孤儿旧会话"
            )
            if pipBridge?.isActive == true {
                pipBridge?.stop()
            }
            deferredTeardown = false
            teardownNow(immediateStop: true)
        }

        func teardown() {
            // 小窗进行中退出播放页（修复轮 11）：内核
            // 不能停——小窗的帧源就是这个 layer。拆除
            // 延迟到小窗关闭，由 PlaybackKeepAlive 经
            // 小窗桥的 deferredTeardownHandler 回调
            // teardownNow；页面还在时小窗不会 active 到
            // 这里（恢复 UI 走 delegate completionHandler）
            if pipBridge?.isActiveOrStarting == true {
                DiaryStore.shared.add(
                    "软件内核小窗进行中退出播放页，内核拆除延迟到小窗关闭"
                )
                // 延迟期间先摘小窗源、断 delegate 回写
                // 通道（修复轮 15，候选 1）：桥不再按新
                // 图层重建控制器，内核回调不再写引擎；
                // coordinator 本体由桥的
                // deferredTeardownOwner 强持有到拆除执行
                pipBridge?.sourceProvider = nil
                deferredTeardown = true
                return
            }
            teardownNow()
        }

        /// 拆除（修复轮 15，候选 2 重排为单次化两拍）：
        /// 旧版在 dismantle 的同一调用栈里同步 stop()
        /// 后立即置 nil，同一份 FFmpeg 资源面临「显式
        /// stop + KSPlayerLayer deinit 再释放」的双重
        /// 拆除竞争。现：① 先置 tornDown/finished 断开
        /// delegate 回写、摘小窗源与引擎控制权、渲染
        /// 视图脱挂；② 下一 runloop 才 stop()；③ 再
        /// 下一拍才把 layer 置 nil。全程凭 tornDown
        /// 只执行一次
        func teardownNow(immediateStop: Bool = false) {
            guard !tornDown else { return }
            tornDown = true
            // 切集影子随表面拆除（2.2.6 线 2）：待命
            // 层先停，引擎侧影子账一并清（引擎主动释
            // 放/关停路径已先调 kernelReleaseShadow，
            // 到这里影子为空、无操作）
            if shadowLayer != nil {
                kernelReleaseShadow()
                engine?.noteShadowSurfaceGone(
                    reason: "表面已拆除"
                )
            }
            if Self.liveCoordinator === self {
                Self.liveCoordinator = nil
            }
            FFmpegDiaryLogHandler.shared.endSession()
            pendingErrorWork?.cancel()
            trackReportWork?.cancel()
            finished = true
            // 小窗桥的小窗源随会话结束摘除（修复轮 12
            // 设立、轮 13 沿用）：桥可能被 PlaybackKeepAlive
            // 继续持有到小窗关闭，摘除后它的 start/stop
            // 只落在已自建的当前控制器上，不再探到新会话
            pipBridge?.sourceProvider = nil
            // 拆除摘自动小窗标志（小窗规则）：防控制器
            // 被系统续命时在非播放界面自动进小窗
            pipBridge?.disableAutoStartForTeardown()
            // 自有层帧旁路随会话结束停（修复轮 22）：
            // 延迟拆除路径下 teardownNow 在小窗关闭后
            // 才执行，旁路在此之前一直供帧
            pipTap?.stop()
            pipTap = nil
            if let engine, engine.softwareControl === self {
                // 控制权交出时 isPlaying 同步清（2.3.0，
                // 症状 1 H3）：本 coordinator 仍是引擎的
                // 控制面时才清——新会话已接管（控制面已
                // 易主）时不动，防旧拆除清掉新会话的播
                // 放态
                engine.noteSoftwareInvalid()
                engine.softwareControl = nil
            }
            guard let layerToStop = layer else { return }
            layerToStop.player.view?.removeFromSuperview()
            container?.host(nil)
            if immediateStop {
                // 替换/引擎关停路径（优化轮 ⑥）：同步
                // stop，不等下一拍——新会话开口前旧会
                // 话必须已经静音；stop 已同步完成，layer
                // 随即置 nil，不再走两拍拆除
                layerToStop.stop()
                if layer === layerToStop { layer = nil }
                return
            }
            DispatchQueue.main.async { [weak self] in
                layerToStop.stop()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.layer === layerToStop else { return }
                    self.layer = nil
                }
            }
        }

        // MARK: KSPlayerLayerDelegate

        @MainActor
        func player(layer: KSPlayerLayer, state: KSPlayerState) {
            // 影子层回调分流（2.2.6 线 2）：只更新影
            // 子就绪记账，绝不落进下面主层的引擎回写
            if isShadowCallbackLayer(layer) {
                handleShadowState(layer: layer, state: state)
                return
            }
            // 身份守卫（2.2.6 审查修复）：墓碑只有一
            // 个弱引用槽，连放两个影子层后，更老的影
            // 子层既非当前影子也非墓碑，会穿过上面的
            // 分流——不是当前主层的回调一律丢弃，
            // 不许落进下面的主层回写（迟到的 .error
            // 会给健康主播放注入假失败、状态回调会
            // host 已死层的 view）
            guard layer === self.layer else { return }
            // 拆除/延迟拆除后断开回写通道（修复轮 15）
            guard !tornDown, !deferredTeardown else { return }
            container?.host(layer.player.view)
            // 采样层入树/尺寸复核（修复轮 21，条目 0(b)）：
            // 赶在桥核对小窗源之前，层若刚被内核换建、
            // 还没入树/没尺寸，先在这里补齐
            syncPiPLayerLayout()
            // 小窗源核对（修复轮 12 设立、轮 13 改自建）：
            // 内核换 displayLayer 时桥按新图层重建自家
            // 控制器，每次状态回调都核对一次；自动启动
            // 标志随之以本 App 设置为准刷新到桥的控制器
            pipBridge?.refreshController()
            pipBridge?.refreshAutoStart()
            // paused 不走通用状态行：要带触发来源（见下）
            if state != .paused {
                engine?.noteSoftwareState(state.description)
            }
            switch state {
            case .readyToPlay:
                reportTrackInfoIfNeeded(layer: layer)
                // 轨道延迟重报（2.3.5，Q2/Q3）：内嵌字
                // 幕轨可能晚于 readyToPlay 才出现（KSPlayer
                // 自家 UI 同样在就绪 1 秒后再取一次），
                // 1 秒后按当前层再报一次；层已换/已拆
                // 时丢弃
                trackReportWork?.cancel()
                let trackWork = DispatchWorkItem { [weak self] in
                    guard let self, self.layer === layer,
                          !self.tornDown, !self.deferredTeardown
                    else { return }
                    self.reportTracksToEngine(layer: layer)
                }
                trackReportWork = trackWork
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 1.0, execute: trackWork
                )
                attachPiPController()
                engine?.noteSoftwareReady()
            case .buffering:
                engine?.noteSoftwareBuffering(true)
            case .bufferFinished:
                engine?.noteSoftwareBuffering(false)
            case .paused:
                engine?.noteSoftwareBuffering(false)
                let byApp = appCommandedPause
                appCommandedPause = false
                engine?.noteSoftwareState(
                    "paused（\(byApp ? "App 指令" : "内核自身触发")）"
                )
                // isPlaying 如实回写（2.2.4 线 A）：进度
                // 回调随暂停停发，不在这里回写就会陈旧
                // 停在 true，把播放页的补续播判据堵死
                engine?.noteSoftwarePaused()
                // 内核自暂停自愈：App 指令暂停绝不顶掉，
                // 只处理内核自身触发且意图在播的暂停
                if !byApp {
                    healSelfPauseIfNeeded()
                }
            case .playedToTheEnd:
                engine?.noteSoftwareEnded()
            case .error:
                // isPlaying 同步清（2.3.0，症状 1 H3）：
                // .error 只报失败不回写 isPlaying，进度
                // 回调一停它就冻在 true，堵死回前台补续
                // 播的 !isPlaying 判据
                engine?.noteSoftwareInvalid()
                scheduleGenericErrorReport()
            default:
                break
            }
        }

        @MainActor
        func player(
            layer: KSPlayerLayer, currentTime: TimeInterval, totalTime: TimeInterval
        ) {
            // 影子层回调分流（2.2.6 线 2）：只查影子
            // 自己的首帧证据，不写引擎进度
            if isShadowCallbackLayer(layer) {
                handleShadowProgress(layer: layer)
                return
            }
            // 身份守卫（2.2.6 审查修复）：同状态入
            // 口——穿过影子分流的迟到进度回调若不属
            // 于当前主层，一律丢弃，不许污染主层进度
            guard layer === self.layer else { return }
            guard !tornDown, !deferredTeardown else { return }
            // 进度回调约 10 次/秒：顺带核对小窗源
            // （修复轮 12 设立、轮 13 改自建）——格式
            // 描述变化引起的图层更换发生在两帧之间，
            // 不等状态回调也能及时按新图层重建控制器
            pipBridge?.refreshController()
            engine?.noteSoftwareProgress(
                time: currentTime, duration: totalTime,
                buffered: layer.player.playableTime,
                playing: layer.player.isPlaying
            )
            lastProgressTime = currentTime
            // 内嵌字幕浮层（2.3.5，Q2）：与 KSPlayer 自
            // 家 UI 同一节拍轮询当前启用字幕轨
            updateSubtitleOverlay(currentTime: currentTime)
            // 自愈生效判定（2.2.4 线 A）：进度越过自愈锚
            // 点 0.25 秒说明播放真推进了，计数清零
            if let anchor = selfPauseHealAnchor,
               currentTime > anchor + 0.25 {
                resetSelfPauseHeal()
            }
            // 首帧证据：MetalPlayView 拿到并处理了解码
            // 帧后 pixelBuffer 才非空；位置推进是墙钟
            // 推算、与渲染无关，不能单独作数
            if !firstFrameReported, kernelHasRenderedFrame() {
                firstFrameReported = true
                // 首帧到达同样算自愈生效（2.2.4 线 A）
                resetSelfPauseHeal()
                engine?.noteSoftwareFirstFrame()
            }
        }

        @MainActor
        func player(layer: KSPlayerLayer, finish error: Error?) {
            // 影子层回调分流（2.2.6 线 2）：影子打开
            // 失败只清影子账，不走 reportFailure
            if isShadowCallbackLayer(layer) {
                if error != nil { failShadow() }
                return
            }
            // 身份守卫（2.2.6 审查修复）：同状态入
            // 口——穿过影子分流的迟到 finish 若不属
            // 于当前主层，一律丢弃，不许给健康主播
            // 放注入假失败
            guard layer === self.layer else { return }
            guard !tornDown, !deferredTeardown else { return }
            if let error {
                pendingErrorWork?.cancel()
                reportFailure(
                    message: error.localizedDescription,
                    error: error as NSError
                )
            }
        }

        @MainActor
        func player(
            layer: KSPlayerLayer, bufferedCount: Int, consumeTime: TimeInterval
        ) {}

        /// .error 状态先到时延迟抢报：等带真错误的
        /// finish（KSPlayerLayer 随后就发），等不到
        /// 才用笼统文案
        private func scheduleGenericErrorReport() {
            guard !finished else { return }
            pendingErrorWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.reportFailure(message: "软件内核打开失败", error: nil)
            }
            pendingErrorWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        }

        /// 状态 error 与 finish(error) 可能先后各报一次：
        /// 引擎侧以 activeKernel 守门，这里再去重一层
        private func reportFailure(message: String, error: NSError?) {
            guard !finished else { return }
            finished = true
            engine?.softwareKernelFailed(message: message, error: error)
        }

        /// 内核选中的流信息（修复轮 8，就绪时打一次）：
        /// 编码名、像素格式、分辨率、帧率、码率都在
        /// FFmpegAssetTrack 的 description 里（经
        /// MediaPlayerTrack 协议取到）；「无视频流」
        /// 或编码为空本身就是定性结论
        private func reportTrackInfoIfNeeded(layer: KSPlayerLayer) {
            guard !trackInfoReported else { return }
            trackInfoReported = true
            let player = layer.player
            // 画面自然尺寸发布给引擎（修复轮 11）：播放页
            // 据此算软件内核的画面矩形锚定弹幕层
            engine?.noteSoftwarePresentationSize(player.naturalSize)
            // 容器帧同步（2.3.5，Q4）：naturalSize 就绪
            // 才是真尺寸，容器按它重算画面帧
            if player.naturalSize.width > 0, player.naturalSize.height > 0 {
                container?.videoSize = player.naturalSize
            }
            // 轨道回填（2.3.5，Q2/Q3）：与日记同一
            // 个枚举点，面板 Section 据此出现
            reportTracksToEngine(layer: layer)
            var parts: [String] = []
            let videos = player.tracks(mediaType: .video)
            if videos.isEmpty {
                parts.append("无视频流")
            }
            for (index, track) in videos.enumerated() {
                parts.append(
                    "视频\(index)：\(track.description)"
                        + "（\(track.isEnabled ? "已选" : "未选")）"
                )
            }
            for (index, track) in player.tracks(mediaType: .audio).enumerated() {
                parts.append(
                    "音频\(index)：\(track.description)"
                        + "（\(track.isEnabled ? "已选" : "未选")）"
                )
            }
            let subtitles = player.tracks(mediaType: .subtitle)
            if !subtitles.isEmpty {
                parts.append("字幕 \(subtitles.count) 条")
            }
            DiaryStore.shared.add(
                "软件内核流信息：\(parts.joined(separator: " · "))"
                    + " · 总长 \(safeSecondsInt(player.duration)) 秒"
            )
        }

        /// 内核自暂停自愈（2.2.4 线 A）：走既有内核播放
        /// 命令通道 kernelPlay() 回发播放；意图以引擎
        /// isPaused（=!intentToPlay）为准，用户手点暂停
        /// 等 App 指令暂停在调用处已按 appCommandedPause
        /// 排除，这里再以意图兜底一道
        private func healSelfPauseIfNeeded() {
            // 小窗内用户暂停不顶（181）：旧版只看
            // appCommandedPause，PiP 暂停不经 App
            // 指令、被当内核自暂停顶掉
            guard pipBridge?.pipUserPaused != true else { return }
            guard let engine, !engine.isPaused else { return }
            if selfPauseHealCount >= 3 {
                if !selfPauseHealGaveUp {
                    selfPauseHealGaveUp = true
                    DiaryStore.shared.add(
                        "软件内核自暂停：自愈 3 次无进度推进，停止自愈"
                    )
                }
                return
            }
            selfPauseHealCount += 1
            selfPauseHealAnchor = lastProgressTime
            DiaryStore.shared.add("软件内核自暂停：按播放意图自动续播")
            kernelPlay()
        }

        /// 自愈计数清零：进度越过锚点、首帧到达、换内容
        /// 三处调用（与 firstFrameReported 同重置口径）；
        /// 另由引擎在回前台时调一次（2.3.7，R2，协议
        /// 方法），给新前台会话 fresh 的 3 次额度
        func resetSelfPauseHeal() {
            selfPauseHealCount = 0
            selfPauseHealAnchor = nil
            selfPauseHealGaveUp = false
        }

        // MARK: SoftwareKernelControlling

        func kernelPlay() {
            appCommandedPause = false
            layer?.player.play()
        }

        func kernelPause() {
            appCommandedPause = true
            layer?.player.pause()
        }

        func kernelIsPlaying() -> Bool {
            layer?.player.isPlaying ?? false
        }

        func kernelStop() {
            teardownNow(immediateStop: true)
        }

        // MARK: 切集影子（2.2.6 线 2）

        /// 影子预开：与主层同一套打开口径（选项工厂
        /// 共用），但静音、视图不可见——视图挂进同一
        /// 容器（在窗内、渲染管线照常跑）、alpha 0、
        /// 不吃手势、压在主画面之下，是「上屏待命但
        /// 不可见」形态；解出首帧后冻住（见
        /// settleShadowIfReady）。表面未就绪（主层不
        /// 在）时直接回告引擎清账，不假造影子
        func kernelPrepareShadow(request: PlaybackRequest) {
            guard !tornDown, layer != nil,
                  let url = request.url else {
                engine?.noteShadowSurfaceGone(reason: "预开失败")
                return
            }
            kernelReleaseShadow()
            KSOptions.firstPlayerType = KSMEPlayer.self
            KSOptions.secondPlayerType = nil
            // 影子预开同主层（2.3.5，Q1）：缓存 EQ 在
            // 开流前落选项，影子首帧即带 EQ
            let shadowOptions = SoftwarePlayerSurface.makeOptions(
                for: request, isShadow: true
            )
            applyEQToOptions(shadowOptions)
            let shadow = KSPlayerLayer(
                url: url, isAutoPlay: true,
                options: shadowOptions,
                delegate: self
            )
            shadow.player.isMuted = true
            shadowLayer = shadow
            shadowRequest = request
            shadowReadyToPlay = false
            shadowFirstFrameSeen = false
            shadowSettled = false
            shadowLastStateName = nil
            if let view = shadow.player.view,
               let container {
                view.removeFromSuperview()
                view.translatesAutoresizingMaskIntoConstraints =
                    false
                container.addSubview(view)
                container.sendSubviewToBack(view)
                NSLayoutConstraint.activate([
                    view.topAnchor.constraint(
                        equalTo: container.topAnchor),
                    view.leadingAnchor.constraint(
                        equalTo: container.leadingAnchor),
                    view.bottomAnchor.constraint(
                        equalTo: container.bottomAnchor),
                    view.trailingAnchor.constraint(
                        equalTo: container.trailingAnchor),
                ])
                view.alpha = 0
                view.isUserInteractionEnabled = false
            }
        }

        /// 影子释放：摘视图、即时 stop（与单实例替换
        /// 关停同口径）；层对象记进墓碑供迟到回调识别
        func kernelReleaseShadow() {
            guard let shadow = shadowLayer else { return }
            shadowLayer = nil
            shadowRequest = nil
            shadowLastStateName = nil
            retiredShadowLayer = shadow
            shadow.player.view?.removeFromSuperview()
            shadow.stop()
        }

        /// 回调层身份判定：当前影子层或已释放影子层
        /// （墓碑）的回调都走影子分流——内部再按「是
        /// 否还是活影子」守门，墓碑回调一律无操作
        private func isShadowCallbackLayer(
            _ candidate: KSPlayerLayer
        ) -> Bool {
            if let shadowLayer, candidate === shadowLayer {
                return true
            }
            if let retiredShadowLayer,
               candidate === retiredShadowLayer {
                return true
            }
            return false
        }

        private func handleShadowState(
            layer: KSPlayerLayer, state: KSPlayerState
        ) {
            guard let shadow = shadowLayer,
                  layer === shadow else { return }
            // 影子层状态落记（2.2.7 修复 4）：旧版影
            // 子回调全程静默，日记里分不清状态/错误
            // 出自影子还是主层——带独立前缀记一行，
            // 只落记、不改任何分流逻辑
            let stateName = state.description
            if shadowLastStateName != stateName {
                shadowLastStateName = stateName
                DiaryStore.shared.add("切集影子层：状态 \(stateName)")
            }
            switch state {
            case .readyToPlay:
                shadowReadyToPlay = true
                settleShadowIfReady(layer: shadow)
            case .error:
                failShadow()
            default:
                break
            }
        }

        private func handleShadowProgress(layer: KSPlayerLayer) {
            guard let shadow = shadowLayer,
                  layer === shadow,
                  !shadowFirstFrameSeen,
                  (layer.player.view as? MetalPlayView)?
                    .pixelBuffer != nil
            else { return }
            shadowFirstFrameSeen = true
            settleShadowIfReady(layer: shadow)
        }

        /// 影子就绪落定：readyToPlay 与首帧证据都到
        /// 齐才算——随即暂停冻住、保持静音，通知引
        /// 擎记账；只执行一次
        private func settleShadowIfReady(layer: KSPlayerLayer) {
            guard !shadowSettled, shadowReadyToPlay,
                  shadowFirstFrameSeen else { return }
            shadowSettled = true
            layer.player.pause()
            layer.player.isMuted = true
            engine?.noteShadowReady()
        }

        /// 影子打开失败：停层清账，只通知引擎释放影
        /// 子——不走 reportFailure，不进正式失败/恢
        /// 复链，正式播放分毫不受影响
        private func failShadow() {
            guard shadowLayer != nil else { return }
            // 影子层失败落记（2.2.7 修复 4）：与主层
            // 失败行区分——这行只代表影子打开失败，
            // 正式播放不受影响，后续的引擎清账行照旧
            DiaryStore.shared.add("切集影子层：打开失败，释放影子")
            kernelReleaseShadow()
            engine?.noteShadowSurfaceGone(reason: "预开失败")
        }

        func kernelSeek(to seconds: Double) {
            layer?.player.seek(time: seconds) { [weak self] _ in
                // seek 落地回告引擎（优化轮 ㉔）：引擎
                // 据此串行化 seek 队列、追最新目标
                self?.engine?.noteSoftwareSeekFinished()
            }
        }

        func kernelSetRate(_ rate: Float, realign: Bool) {
            guard let layer else { return }
            let changed = layer.player.playbackRate != rate
            layer.player.playbackRate = rate
            // 切速重对齐（2.4.0 音画同步）：KSPlayer 变速
            // 只改音频 atempo 与视频时钟倍率，已入队帧
            // 仍按旧速率时间戳出队，倍速越高音画漂移
            // 越大且不自愈。切速后防抖 250ms 微 seek
            // 回当前位，冲掉新旧速率混排的音视频队列、
            // 以同一 PTS 重新起钟；连点切速只对齐一次
            guard changed, realign, layer.player.isPlaying else { return }
            rateRealignWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let layer = self.layer,
                      layer.player.isPlaying,
                      !self.tornDown, !self.deferredTeardown
                else { return }
                let position = layer.player.currentPlaybackTime
                guard position.isFinite, position > 0 else { return }
                layer.player.seek(time: position) { _ in }
            }
            rateRealignWork = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 0.25, execute: work
            )
        }

        func kernelSetMuted(_ muted: Bool) {
            layer?.player.isMuted = muted
        }

        func kernelSetVolume(_ volume: Float) {
            // KSPlayer 无 volume 成员：走 FFmpeg
            // 音频滤镜 volume= 上限，与 EQ 同机制
            // 就地重建滤镜图、不重开流；只动
            // volume= 项，其余音频滤镜原样保留
            guard let layer else { return }
            var filters = layer.options.audioFilters.filter {
                !$0.hasPrefix("volume=")
            }
            if volume < 1 {
                filters.append(
                    "volume="
                        + String(format: "%.2f", volume))
            }
            layer.options.audioFilters = filters
        }

        /// 画面调节（2.3.5，Q1）：KSPlayer 滤镜面。
        /// MEFilter 每帧拿同一份 KSOptions 调
        /// filter(options:)——滤镜串变了就地重建滤
        /// 镜图、不重开流（KSPlayer 2.3.4 源码核实：
        /// MEPlayer/Filter.swift，`self.filters !=
        /// filters` 时 setup）。参数口径与系统侧
        /// CIColorControls 同源：亮度 /200、对比度与
        /// 饱和度 1 + /100。只替换串里已有的 eq= 项，
        /// 旋转视频 KSPlayer 追加的 transpose/hflip
        /// 等不动。注意：滤镜只在 FFmpeg 软解帧上
        /// 生效；开流时 EQ 非零已由 applyEQToOptions
        /// 关硬解（见该方法注释），live 改值不碰解
        /// 码方式
        func kernelSetVideoEQ(brightness: Int, contrast: Int, saturation: Int) {
            eqBrightness = brightness
            eqContrast = contrast
            eqSaturation = saturation
            applyCachedEQ(to: layer)
        }

        /// 开流前 EQ 落选项（2.3.5，Q1）：KSPlayer 自
        /// 家的旋转/隔行代码就是这么干的——要挂滤镜
        /// 先关硬解（MEPlayerItem.swift:364、KSOptions
        /// .swift:314：挂 transpose/yadif 前都把
        /// hardwareDecode 置 false），因为滤镜图只
        /// 接软解帧，硬解帧会建图失败静默直通、滑杆
        /// 又变假按钮。本 App 默认 asynchronousDecom
        /// pression 为 false，视频恒走 FFmpegDecode，
        /// 但 hardwareDecode 为真时解码器出 VideoTool
        /// box 硬件帧；EQ 非零时开流即关硬解，EQ 回
        /// 零的流保持软解到下次开流（不中途重开）
        private func applyEQToOptions(_ options: KSOptions) {
            let eq = currentEQValues()
            if eq.brightness == 0, eq.contrast == 0, eq.saturation == 0 {
                return
            }
            options.hardwareDecode = false
            options.videoFilters = [eqFilterString(eq)]
        }

        /// 缓存 EQ 的三值口径（协调器内读；引擎侧
        /// 同源值见 PlaybackEngine.currentEQ）
        private func currentEQValues() -> (
            brightness: Int, contrast: Int, saturation: Int
        ) {
            (eqBrightness, eqContrast, eqSaturation)
        }

        /// EQ 滤镜串：FFmpeg eq 滤镜，亮度 -1…1、对比
        /// 度与饱和度为乘子（默认 1），与系统侧
        /// CIColorControls 的 /200、1 + /100 同口径
        private func eqFilterString(
            _ eq: (brightness: Int, contrast: Int, saturation: Int)
        ) -> String {
            "eq=brightness=\(String(format: "%.3f", Double(eq.brightness) / 200.0))"
                + ":contrast=\(String(format: "%.3f", 1.0 + Double(eq.contrast) / 100.0))"
                + ":saturation=\(String(format: "%.3f", 1.0 + Double(eq.saturation) / 100.0))"
        }

        /// 把缓存 EQ 打到某层的选项上（live 改值与影
        /// 子接管用）：只动 eq= 项，其余滤镜（旋转等）
        /// 原样保留；全零即摘掉 eq= 项
        private func applyCachedEQ(to targetLayer: KSPlayerLayer?) {
            guard let targetLayer else { return }
            let eq = currentEQValues()
            var filters = targetLayer.options.videoFilters.filter {
                !$0.hasPrefix("eq=")
            }
            if eq.brightness != 0 || eq.contrast != 0 || eq.saturation != 0 {
                filters.append(eqFilterString(eq))
            }
            targetLayer.options.videoFilters = filters
        }

        /// 画面比例落容器（2.3.5，Q4）：容器按系统侧
        /// PlayerContainerView.frame 同一公式算帧，
        /// 渲染视图在框内拉伸填满（等价系统侧
        /// videoGravity .resize）。videoSize 取内核
        /// naturalSize，未知时容器回退整屏
        private func applyFit(_ fit: VideoFitMode) {
            container?.fit = fit
            // 尺寸未知回退整屏：naturalSize 未就绪时不
            // 吃引擎里上集残留的旧尺寸（reportTrackInfo
            // IfNeeded 就绪后会写真尺寸）
            if let natural = layer?.player.naturalSize,
               natural.width > 0, natural.height > 0 {
                container?.videoSize = natural
            } else {
                container?.videoSize = .zero
            }
            layer?.player.contentMode = .scaleToFill
        }

        /// 轨道切换（2.3.5，Q2/Q3）：面板按 ks- id 点
        /// 选。player.select(track:) 内按 mediaType 独
        /// 占 isEnabled；文本字幕只置位不 seek（KSPlayer
        /// 2.3.4 源码：MEPlayerItem.select 对文本字幕
        /// 直接 return false、不 seek，靠 isEnabled 生
        /// 效），音轨切完 seek 回原位。选完立即重报
        /// 轨，面板对勾当场跟上
        func kernelSelectTrack(id: String) {
            guard let player = layer?.player else { return }
            if id == "ks-sub-off" {
                player.tracks(mediaType: .subtitle).forEach {
                    $0.isEnabled = false
                }
                updateSubtitleOverlay(currentTime: engine?.currentTime ?? 0)
            } else if id.hasPrefix("ks-sub-"),
                      let trackID = Int32(id.dropFirst("ks-sub-".count)),
                      let track = player.tracks(mediaType: .subtitle)
                        .first(where: { $0.trackID == trackID }) {
                player.select(track: track)
            } else if id.hasPrefix("ks-audio-"),
                      let trackID = Int32(id.dropFirst("ks-audio-".count)),
                      let track = player.tracks(mediaType: .audio)
                        .first(where: { $0.trackID == trackID }) {
                player.select(track: track)
            } else {
                return
            }
            if let layer {
                reportTracksToEngine(layer: layer)
            }
        }

        /// 轨道回填（2.3.5，Q2/Q3）：把 player.tracks
        /// 枚举到的音轨/字幕轨推给引擎（面板 Section
        /// 的出现条件就靠它）。字幕首行恒为「关闭」，
        /// 无轨启用时选中；标题取 KSPlayer 的 name
        /// （元数据 title / 语言码 / 编解码名），空
        /// 时退回「音轨 N」「字幕 N」
        /// 字幕偏好已应用的轨道签名（改动14）：轨道
        /// 集合变化（新集/新层）才套用字幕开关，
        /// 同集重复上报与播放器内手动选轨不被覆盖
        private var subtitlePreferenceSignature = ""

        private func reportTracksToEngine(layer: KSPlayerLayer) {
            guard let engine, !tornDown, !deferredTeardown else { return }
            let player = layer.player
            // 字幕设置开关（改动14）：关 = 新轨道集合
            // 出现时禁用全部字幕轨；开 = 不动片源默认
            let subtitleTracks = player.tracks(mediaType: .subtitle)
            let signature = subtitleTracks
                .map { String($0.trackID) }.joined(separator: ",")
            if signature != subtitlePreferenceSignature {
                subtitlePreferenceSignature = signature
                let enabled = UserDefaults.standard.object(
                    forKey: "lvguo.subtitle.enabled"
                ) as? Bool ?? true
                if !enabled {
                    subtitleTracks.forEach { $0.isEnabled = false }
                }
            }
            let audio = player.tracks(mediaType: .audio).enumerated().map {
                index, track in
                PlaybackEngine.TrackOption(
                    id: "ks-audio-\(track.trackID)",
                    title: trackDisplayTitle(
                        track, fallback: "音轨 \(index + 1)"
                    ),
                    selected: track.isEnabled
                )
            }
            let subtitles = player.tracks(mediaType: .subtitle)
            var subtitle: [PlaybackEngine.TrackOption] = [
                PlaybackEngine.TrackOption(
                    id: "ks-sub-off", title: "关闭",
                    selected: subtitles.allSatisfy { !$0.isEnabled }
                )
            ]
            subtitle += subtitles.enumerated().map { index, track in
                PlaybackEngine.TrackOption(
                    id: "ks-sub-\(track.trackID)",
                    title: trackDisplayTitle(
                        track, fallback: "字幕 \(index + 1)"
                    ),
                    selected: track.isEnabled
                )
            }
            engine.noteSoftwareTracks(audio: audio, subtitle: subtitle)
        }

        private func trackDisplayTitle(
            _ track: MediaPlayerTrack, fallback: String
        ) -> String {
            track.name.isEmpty ? fallback : track.name
        }

        /// 内嵌字幕浮层轮询（2.3.5，Q2）：裸 KSPlayerLayer
        /// 不带字幕渲染（渲染是 KSPlayer 自家 VideoPlayerView
        /// 的活：每进度回调取 selectedSubtitleInfo.search
        /// (for:) 贴文本/图），本 App 用同一口径自贴——
        /// 进度回调约 10 次/秒，取当前启用轨在此时刻的
        /// 字幕段，文本或图有变才动浮层
        private func updateSubtitleOverlay(currentTime: TimeInterval) {
            guard let player = layer?.player else { return }
            let part = player.subtitleDataSouce?.infos
                .first { $0.isEnabled }?
                .search(for: currentTime).first
            let text = part?.text?.string
            let image = part?.image
            guard text != lastSubtitleText || image !== lastSubtitleImage
            else { return }
            lastSubtitleText = text
            lastSubtitleImage = image
            container?.setSubtitle(text: part?.text, image: image)
        }

        func kernelSnapshot() async -> CGImage? {
            await layer?.player.thumbnailImageAtCurrentTime()
        }

        /// 首帧是否已真正渲染：渲染视图拿到过解码帧
        func kernelHasRenderedFrame() -> Bool {
            (layer?.player.view as? MetalPlayView)?.pixelBuffer != nil
        }

        /// 小窗会话是否真的在跑（2.2.16 立、2.3.0 改口
        /// 径）：只认控制器的 isPictureInPictureActive
        /// 地面真值。旧版是桥旗与控制器真值的或运算，
        /// 桥旗卡死（didStop 丢失）时单单独判阻塞，与
        /// 2.2.16「旗卡死不阻塞」的口径不一致——卡死
        /// 的旗会同时堵死回前台恢复、延迟复查、三路自
        /// 愈与画面占位。桥旗只作参考，不再单独判阻塞
        func kernelPiPActuallyActive() -> Bool {
            pipBridge?.controllerIsActive == true
        }

        /// 渲染视图是否已上屏：在 window 内、frame
        /// 非零、未隐藏（不含帧证据，帧证据单独查）
        func kernelIsPresented() -> Bool {
            guard let view = layer?.player.view else { return false }
            return view.window != nil
                && !view.isHidden
                && view.frame.width > 0 && view.frame.height > 0
        }

        /// 视图状态一句话（取证用）：window 有无 /
        /// frame / hidden / alpha / 父视图链
        func kernelViewStateDescription() -> String {
            guard let view = layer?.player.view else { return "渲染视图不存在" }
            var chain: [String] = []
            var node: UIView? = view
            while let current = node, chain.count < 6 {
                chain.append(String(describing: type(of: current)))
                node = current.superview
            }
            let frame = "\(Int(view.frame.width))×\(Int(view.frame.height))"
            return "window \(view.window != nil ? "有" : "无") · frame \(frame)"
                + " · hidden \(view.isHidden) · alpha \(String(format: "%.2f", view.alpha))"
                + " · 父链 \(chain.joined(separator: " ← "))"
        }

        /// 强制重挂渲染视图（在播但未上屏时的一次自愈）
        func kernelRehost() {
            guard let view = layer?.player.view else { return }
            // 容器已脱离 window 时容器内重挂必然无效
            //（2.3.3，问题 2，#97 实证：重挂后仍 window
            // 无）——改请引擎做 SwiftUI 表面强制重建
            //（新 coordinator、新容器、新 attach），不
            // 再原地空挂
            if container?.window == nil {
                DiaryStore.shared.add(
                    "软件视图重挂跳过：容器已离窗（window nil），改请表面强制重建（\(kernelViewStateDescription())）"
                )
                engine?.requestSoftwareSurfaceRebuild(reason: "容器离窗重挂无效")
                return
            }
            container?.host(view, force: true)
            DiaryStore.shared.add(
                "软件视图重挂自愈（\(kernelViewStateDescription())）"
            )
        }

        /// 完整父链（取证用，2.3.3，问题 2）：
        /// kernelViewStateDescription 只截 6 层，脱钩
        /// 点在 PlatformContainer 之上时看不见；这里
        /// 沿 superview 走到顶（上限 12 层，含 UIWindow）
        private func fullParentChainDescription() -> String {
            guard let view = layer?.player.view else { return "渲染视图不存在" }
            var chain: [String] = []
            var node: UIView? = view
            while let current = node, chain.count < 12 {
                chain.append(String(describing: type(of: current)))
                node = current.superview
            }
            let windowText = view.window != nil ? "有" : "无"
            return "window \(windowText) · 全父链 \(chain.joined(separator: " ← "))"
        }

        /// 容器离窗处理（2.3.3，问题 2）：didMoveToWindow
        /// 的离窗分支回调到此。离窗本身在滑走/退后台
        /// 时是正常的，只在「本 coordinator 仍是引擎
        /// 控制面、引擎意图仍在播、阶段已就绪、非小
        /// 窗进行中、未拆除」时记一行并请引擎强制重
        /// 建表面；其余情形静默（防滑走/拆表面时刷
        /// 日记与误重建）。注意：进度回调随暂停停摆，
        /// 5 秒看门狗检不出这种脱钩，离窗回调是唯一
        /// 的活信号，必须在此直接请重建、不只记账
        func noteContainerDetached() {
            guard !tornDown, !deferredTeardown,
                  let engine,
                  engine.softwareControl === self,
                  engine.phase == .ready,
                  !engine.isPaused,
                  !kernelPiPActuallyActive()
            else { return }
            if Date().timeIntervalSince(lastDetachedLogAt) < 10 {
                engine.requestSoftwareSurfaceRebuild(reason: "容器离窗")
                return
            }
            lastDetachedLogAt = Date()
            DiaryStore.shared.add(
                "软件容器离窗：\(fullParentChainDescription())"
                    + " · phase=ready · 在播意图 · 位置 \(safeSecondsInt(engine.currentTime)) 秒"
            )
            engine.requestSoftwareSurfaceRebuild(reason: "容器离窗")
        }
    }
}

/// 承载内核渲染视图的容器（2.3.5，Q4）：画面比例
/// 不再靠内核 contentMode 三档近似——容器按系统侧
/// PlayerContainerView.frame 同一公式（fit + 视频
/// 自然尺寸）算帧，渲染视图框内拉伸填满，8 档与系
/// 统侧逐项一致。帧在 layoutSubviews 里每布局一遍
/// 重算（容器首帧 bounds 为零时挂入、后续布局变化
/// 照常跟随）；另贴一层内嵌字幕浮层（Q2，见
/// setSubtitle），不吃手势、只显示。
final class SoftwarePlayerContainerView: UIView {
    private weak var hostedView: UIView?
    /// 当前画面比例（coordinator 经 applyFit 写）
    var fit: VideoFitMode = .auto {
        didSet { if oldValue != fit { setNeedsLayout() } }
    }
    /// 视频自然尺寸（coordinator 在 naturalSize 就
    /// 绪时写）；未知时 frame 回退整屏
    var videoSize: CGSize = .zero {
        didSet { if oldValue != videoSize { setNeedsLayout() } }
    }
    /// 容器入窗回调（coordinator 注册）：入窗时复核挂载
    var onWindowAttached: (() -> Void)?
    /// 容器离窗回调（coordinator 注册，2.3.3，问题 2）：
    /// 离窗时甄别是否病态脱钩（见 coordinator 的
    /// noteContainerDetached），只在意图在播时处理
    var onWindowDetached: (() -> Void)?

    /// 内嵌字幕文本浮层（2.3.5，Q2）：KSPlayer 自家
    /// UI 同款位置——画面底部居中；纯展示不吃手势
    private let subtitleLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 17, weight: .semibold)
        label.textColor = .white
        label.shadowColor = .black
        label.shadowOffset = CGSize(width: 0, height: 1)
        label.isUserInteractionEnabled = false
        label.isHidden = true
        return label
    }()

    /// 内嵌图片字幕浮层（PGS/DVDSub 等）：与文本浮
    /// 层同一锚点，二者同一时刻只现其一
    private let subtitleImageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(subtitleLabel)
        addSubview(subtitleImageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func host(_ view: UIView?, force: Bool = false) {
        if !force, hostedView === view, view?.superview === self {
            return
        }
        hostedView?.removeFromSuperview()
        hostedView = view
        guard let view else { return }
        view.removeFromSuperview()
        // 帧托管：不钉约束，帧由 layoutSubviews 按
        // fit + videoSize 算；字幕浮层随后置顶
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = []
        addSubview(view)
        sendSubviewToBack(view)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let hostedView {
            hostedView.frame = PlayerContainerView.frame(
                fit: fit, videoSize: videoSize, box: bounds
            )
        }
        layoutSubtitleOverlay()
        bringSubviewToFront(subtitleLabel)
        bringSubviewToFront(subtitleImageView)
    }

    /// 字幕浮层布局：锚在画面（渲染视图帧）底部，
    /// 不是容器底部——竖屏播横屏视频时上下黑边不
    /// 贴字幕；文本与图同一锚点，只现其一
    private func layoutSubtitleOverlay() {
        let pictureRect = hostedView?.frame ?? bounds
        guard pictureRect.width > 0, pictureRect.height > 0 else { return }
        let maxWidth = min(pictureRect.width - 32, bounds.width - 32)
        guard maxWidth > 0 else { return }
        if !subtitleLabel.isHidden {
            let size = subtitleLabel.sizeThatFits(
                CGSize(width: maxWidth, height: .greatestFiniteMagnitude)
            )
            subtitleLabel.frame = CGRect(
                x: pictureRect.midX - size.width / 2,
                y: pictureRect.maxY - size.height - 12,
                width: size.width, height: size.height
            )
        }
        if !subtitleImageView.isHidden, let image = subtitleImageView.image {
            let maxHeight = pictureRect.height * 0.3
            let scale = min(
                maxWidth / image.size.width,
                maxHeight / image.size.height, 1
            )
            let size = CGSize(
                width: image.size.width * scale,
                height: image.size.height * scale
            )
            subtitleImageView.frame = CGRect(
                x: pictureRect.midX - size.width / 2,
                y: pictureRect.maxY - size.height - 12,
                width: size.width, height: size.height
            )
        }
    }

    /// 字幕内容更新（coordinator 轮询后调）：文本与
    /// 图只现其一；都空即隐藏
    /// 字幕字号倍率（改动14，字幕设置页写
    /// UserDefaults）：浮层基准 17pt × 倍率，
    /// 每段字幕更新时现读，改完下段即生效
    private var subtitleFontScale: CGFloat {
        let stored = UserDefaults.standard.double(
            forKey: "lvguo.subtitle.fontScale"
        )
        return stored > 0 ? CGFloat(stored) : 1
    }

    func setSubtitle(text: NSAttributedString?, image: UIImage?) {
        let fontSize = 17 * subtitleFontScale
        if subtitleLabel.font.pointSize != fontSize {
            subtitleLabel.font = .systemFont(
                ofSize: fontSize, weight: .semibold
            )
        }
        if let image {
            subtitleImageView.image = image
            subtitleImageView.isHidden = false
            subtitleLabel.isHidden = true
        } else if let text, !text.string.isEmpty {
            subtitleLabel.attributedText = text
            subtitleLabel.isHidden = false
            subtitleImageView.isHidden = true
        } else {
            subtitleLabel.isHidden = true
            subtitleImageView.isHidden = true
        }
        setNeedsLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            onWindowAttached?()
        } else {
            // 离窗分支（2.3.3，问题 2）：旧版只处理入
            // 窗，脱钩期无人补挂；现回调 coordinator
            // 甄别（滑走/退后台的正常离窗静默处理）
            onWindowDetached?()
        }
    }
}
