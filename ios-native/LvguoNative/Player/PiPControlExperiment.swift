import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import SwiftUI
import UIKit

// MARK: - 小窗对照实验（修复轮 24）

/// 对照实验（修复轮 24）：软件内核小窗走到「App 侧
/// 全部指标合格、possible 恒假、系统零报错」已经三轮
/// （诊断见 round24-pip-diagnosis.md），继续给生产链
/// 加日记挖不出新东西。本实验把变量砍到最少：帧是
/// App 自己合成的标准 BGRA 帧（640x360、30fps、内容
/// 每帧变化）、时间戳由锚定主机时钟的时间基直接给、
/// 回放代理是极简实现（固定 600 秒时长、永不暂停、
/// 不经内核转发），只有「自有采样层 + 控制器」这套
/// 接线与生产链同款（宿主视图直接复用生产的
/// SoftwarePiPSampleView）。判读：
/// - 实验里 possible 能翻真/小窗能起：接线与场景无
///   罪，嫌疑回到生产链的帧（格式/内容）或内核转发
///   的代理答案或旁路的时间基同步；
/// - 实验里同样恒假：帧与内核都无罪，问题在本 App
///   的控制器/场景接线本身，集中查接线。
/// 入口在「我的 → 诊断 → 小窗对照实验」，只在用户
/// 打开该页时运行，离开即停，不碰生产播放链。

/// 实验回放代理（极简）：答案全部写死为最标准的
/// 「正在播、有限时长」，与生产链经 KSMEPlayer 转发
/// 的答案形成对照；系统每次来问都落首条日记
final class PiPControlExperimentPlaybackDelegate:
    NSObject, AVPictureInPictureSampleBufferPlaybackDelegate {
    private var queryLogged = false

    private func noteQuery() {
        guard !queryLogged else { return }
        queryLogged = true
        DiaryStore.shared.add("小窗对照实验：系统已开始查询回放状态")
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        noteQuery()
        DiaryStore.shared.add(
            "小窗对照实验：系统 setPlaying → \(playing)（实验源恒播，仅记录）"
        )
    }

    func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        noteQuery()
        return CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: 600, preferredTimescale: 600)
        )
    }

    func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        noteQuery()
        return false
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        DiaryStore.shared.add(
            "小窗对照实验：渲染尺寸变为"
                + " \(newRenderSize.width)x\(newRenderSize.height)"
        )
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime
    ) async {
        DiaryStore.shared.add(
            "小窗对照实验：系统请求跳过"
                + " \(String(format: "%.0f", skipInterval.seconds))"
                + " 秒（实验源不跳，仅记录）"
        )
    }

    func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        false
    }
}

/// 实验喂帧器：CADisplayLink 节拍合成 BGRA 帧，按
/// 时间基当前时刻打 PTS（时长 1/30）入队自有层；
/// 帧内容为随帧轮换的底色 + 移动白条，保证相邻帧
/// 真实不同（静止帧可能被系统当作无内容）
final class PiPControlExperimentFeeder {
    let hostView = SoftwarePiPSampleView()
    var sampleLayer: AVSampleBufferDisplayLayer {
        hostView.sampleLayer
    }
    private(set) var enqueuedCount = 0
    private(set) var droppedCount = 0
    /// 首帧入队回调（主线程）：格式描述此时已建立，
    /// 实验控制器按生产链同一判据在此之后才自建
    var onFirstFrame: (() -> Void)?

    private var displayLink: CADisplayLink?
    private var linkProxy: PiPControlExperimentLinkProxy?
    private var timebase: CMTimebase?
    private var formatDescription: CMVideoFormatDescription?
    private var frameIndex = 0
    private var lastEnqueuedPTS: Double = -1
    private var started = false

    private static let width = 640
    private static let height = 360
    private static let frameDuration = 1.0 / 30.0

    func start() {
        guard !started else { return }
        started = true
        var created: CMTimebase?
        _ = CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &created
        )
        timebase = created
        sampleLayer.controlTimebase = created
        sampleLayer.videoGravity = .resizeAspect
        if let created {
            let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
            _ = CMTimebaseSetRateAndAnchorTime(
                created, rate: 1.0,
                anchorTime: .zero, immediateSourceTime: hostNow
            )
        }
        let proxy = PiPControlExperimentLinkProxy()
        proxy.feeder = self
        linkProxy = proxy
        let link = CADisplayLink(
            target: proxy,
            selector: #selector(PiPControlExperimentLinkProxy.onTick)
        )
        link.add(to: .main, forMode: .common)
        displayLink = link
        DiaryStore.shared.add("小窗对照实验：合成帧喂入启动（640x360 BGRA）")
    }

    func stop() {
        guard started else { return }
        started = false
        displayLink?.invalidate()
        displayLink = nil
        linkProxy = nil
        DiaryStore.shared.add(
            "小窗对照实验：喂入停止（共入队 \(enqueuedCount) 帧"
                + " · 丢弃 \(droppedCount) 帧）"
        )
    }

    func tick() {
        guard started, let timebase else { return }
        let nowTime = CMTimebaseGetTime(timebase)
        guard nowTime.isValid else { return }
        let now = nowTime.seconds
        guard now.isFinite else { return }
        if lastEnqueuedPTS >= 0,
           now - lastEnqueuedPTS < Self.frameDuration * 0.9 {
            return
        }
        guard sampleLayer.isReadyForMoreMediaData else {
            droppedCount += 1
            return
        }
        guard let pixelBuffer = makePixelBuffer(frame: frameIndex)
        else { return }
        if formatDescription == nil {
            var created: CMVideoFormatDescription?
            let status =
                CMVideoFormatDescriptionCreateForImageBuffer(
                    allocator: kCFAllocatorDefault,
                    imageBuffer: pixelBuffer,
                    formatDescriptionOut: &created
                )
            guard status == noErr, let created else {
                DiaryStore.shared.add(
                    "小窗对照实验：格式描述建立失败"
                        + "（OSStatus \(status)）"
                )
                return
            }
            formatDescription = created
            DiaryStore.shared.add(
                "小窗对照实验：格式描述建立 640x360 · 像素格式 BGRA"
            )
        }
        guard let formatDescription else { return }
        var timing = CMSampleTimingInfo(
            duration: CMTime(
                seconds: Self.frameDuration,
                preferredTimescale: 600
            ),
            presentationTimeStamp: CMTime(
                seconds: now, preferredTimescale: 600
            ),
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
        lastEnqueuedPTS = now
        frameIndex += 1
        if enqueuedCount == 1 {
            DiaryStore.shared.add("小窗对照实验：首帧入队")
            onFirstFrame?()
        }
    }

    /// 合成一帧：整帧铺随帧轮换的底色，再画一条随帧
    /// 移动的白竖条（BGRA 每像素 4 字节，逐行写）
    private func makePixelBuffer(frame: Int) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            Self.width, Self.height,
            kCVPixelFormatType_32BGRA,
            nil, &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else {
            return nil
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer)
        else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let blue = UInt8(80 + (frame * 3) % 120)
        let green = UInt8(60 + (frame * 5) % 140)
        let red = UInt8(120 + (frame * 7) % 100)
        let barX = (frame * 8) % max(width - 40, 1)
        for row in 0..<height {
            let rowPointer = base.advanced(by: row * bytesPerRow)
            let pixels = rowPointer
                .assumingMemoryBound(to: UInt8.self)
            for column in 0..<width {
                let offset = column * 4
                if column >= barX, column < barX + 40 {
                    pixels[offset] = 255
                    pixels[offset + 1] = 255
                    pixels[offset + 2] = 255
                    pixels[offset + 3] = 255
                } else {
                    pixels[offset] = blue
                    pixels[offset + 1] = green
                    pixels[offset + 2] = red
                    pixels[offset + 3] = 255
                }
            }
        }
        return pixelBuffer
    }
}

/// CADisplayLink 弱目标代理：与生产旁路同款，隔断
/// link 强持 target 的成环
private final class PiPControlExperimentLinkProxy: NSObject {
    weak var feeder: PiPControlExperimentFeeder?

    @objc func onTick() {
        feeder?.tick()
    }
}

/// 实验控制器：与生产桥同款的建法（ContentSource +
/// delegate + possible 的 KVO），事件全量落日记；
/// 页面状态文字同步给 SwiftUI
final class PiPControlExperiment: NSObject, ObservableObject,
    AVPictureInPictureControllerDelegate {
    @Published var isPossible = false
    @Published var isActive = false
    @Published var statusText = "正在喂入合成帧…"

    let feeder = PiPControlExperimentFeeder()
    private let playbackDelegate =
        PiPControlExperimentPlaybackDelegate()
    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var startWatchdog: DispatchWorkItem?
    private var started = false

    func startIfNeeded() {
        guard !started else { return }
        started = true
        PlaybackEngine.configureAudioSession()
        let modes = Bundle.main.object(
            forInfoDictionaryKey: "UIBackgroundModes"
        ) as? [String] ?? []
        let session = AVAudioSession.sharedInstance()
        DiaryStore.shared.add(
            "小窗对照实验取证：UIBackgroundModes=\(modes)"
                + " · 音频会话 category=\(session.category.rawValue)"
                + " mode=\(session.mode.rawValue)"
        )
        feeder.onFirstFrame = { [weak self] in
            self?.buildController()
        }
        feeder.start()
    }

    func stopAll() {
        guard started else { return }
        started = false
        startWatchdog?.cancel()
        startWatchdog = nil
        possibleObservation = nil
        controller?.delegate = nil
        controller = nil
        feeder.stop()
    }

    private func buildController() {
        guard controller == nil else { return }
        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: feeder.sampleLayer,
            playbackDelegate: playbackDelegate
        )
        let created = AVPictureInPictureController(
            contentSource: contentSource)
        created.delegate = self
        created.canStartPictureInPictureAutomaticallyFromInline
            = false
        controller = created
        possibleObservation = created.observe(
            \AVPictureInPictureController.isPictureInPicturePossible,
            options: [.initial, .new]
        ) { [weak self] controller, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let value = controller.isPictureInPicturePossible
                guard value != self.isPossible else { return }
                self.isPossible = value
                DiaryStore.shared.add(
                    "小窗对照实验 possible 变为 \(value)"
                )
                if value {
                    self.statusText = "possible 已翻真，可以点「开始小窗」"
                }
            }
        }
        isPossible = created.isPictureInPicturePossible
        DiaryStore.shared.add(
            "小窗对照实验：控制器已建"
                + "（supported="
                + "\(AVPictureInPictureController.isPictureInPictureSupported())"
                + " possible=\(isPossible)"
                + " 层状态 \(feeder.sampleLayer.status.rawValue)"
                + " 宿主入窗 \(feeder.hostView.window != nil)）"
        )
        statusText = isPossible
            ? "possible 已翻真，可以点「开始小窗」"
            : "控制器已建，正在等 possible 翻真…"
    }

    func startPiP() {
        guard let controller else {
            statusText = "控制器还没建好（等首帧）"
            return
        }
        DiaryStore.shared.add(
            "小窗对照实验：启动请求（possible=\(isPossible)）"
        )
        controller.startPictureInPicture()
        startWatchdog?.cancel()
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, !self.isActive else { return }
            DiaryStore.shared.add(
                "小窗对照实验：启动 2.5 秒无响应"
                    + "（possible=\(self.isPossible)）"
            )
            self.statusText = "启动无响应，possible 仍为"
                + " \(self.isPossible)（看日记）"
        }
        startWatchdog = watchdog
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 2.5, execute: watchdog)
    }

    func stopPiP() {
        controller?.stopPictureInPicture()
    }

    func pictureInPictureControllerWillStartPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        DiaryStore.shared.add("小窗对照实验：即将开始")
    }

    func pictureInPictureControllerDidStartPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        startWatchdog?.cancel()
        isActive = true
        statusText = "小窗已开始——实验链路通"
        DiaryStore.shared.add("小窗对照实验：已开始")
    }

    func pictureInPictureControllerWillStopPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        DiaryStore.shared.add("小窗对照实验：即将关闭")
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ controller: AVPictureInPictureController
    ) {
        isActive = false
        statusText = "小窗已关闭"
        DiaryStore.shared.add("小窗对照实验：已关闭")
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        startWatchdog?.cancel()
        statusText = "启动失败（原因看日记）"
        DiaryStore.shared.add(
            "小窗对照实验启动失败（系统原话）："
                + Self.describeErrorChain(error)
        )
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler
            completionHandler: @escaping (Bool) -> Void
    ) {
        DiaryStore.shared.add("小窗对照实验：系统请求恢复界面，直接应允")
        completionHandler(true)
    }

    /// NSError 链原文：与生产桥同款展开（上限 5 层）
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
}

/// 实验宿主视图的 SwiftUI 包装
private struct PiPControlSampleHostView: UIViewRepresentable {
    let hostView: UIView

    func makeUIView(context: Context) -> UIView { hostView }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// 小窗对照实验页（诊断组入口）：画面区实时显示合
/// 成帧，状态行显示 possible/层状态，按钮手动启动
struct PiPControlExperimentView: View {
    @StateObject private var experiment = PiPControlExperiment()

    var body: some View {
        SettingsGroupPage(title: "小窗对照实验") {
            GlassSettingsCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("本页用 App 合成的标准画面喂同一套小窗层，"
                        + "与真实播放的小窗互为对照：这边能起，"
                        + "问题就在真实帧或内核答案；这边也不能起，"
                        + "问题在小窗接线本身。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    PiPControlSampleHostView(
                        hostView: experiment.feeder.hostView
                    )
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .background(Color.black)
                    Text(experiment.statusText)
                        .font(.subheadline)
                    HStack(spacing: 16) {
                        Text("possible："
                            + (experiment.isPossible ? "真" : "假"))
                            .font(.subheadline)
                        Text("小窗中："
                            + (experiment.isActive ? "是" : "否"))
                            .font(.subheadline)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            GlassSettingsCard {
                HStack(spacing: 12) {
                    Button("开始小窗") {
                        experiment.startPiP()
                    }
                    .font(.subheadline)
                    Button("停止小窗") {
                        experiment.stopPiP()
                    }
                    .font(.subheadline)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .onAppear { experiment.startIfNeeded() }
        .onDisappear { experiment.stopAll() }
    }
}
