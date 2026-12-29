import ActivityKit
import MediaPlayer
import UIKit

/// 灵动岛 / 锁屏正在播放（修复轮 29）：播放页进
/// 入时启动一条 Live Activity（锁屏横幅 + 灵动
/// 岛显示剧名、集数、进度、播放状态），同时维护
/// MPNowPlaying（锁屏与控制中心的标题与进度）
/// 与远程命令（锁屏上可暂停/播放/拖进度）。播
/// 放页退出即收尾。用户在系统设置里关掉实时活
/// 动时只剩正在播放信息，不报错
@MainActor
final class PlaybackActivityManager: NSObject, ObservableObject {
    private var activity: Activity<PlaybackActivityAttributes>?
    private weak var engine: PlaybackEngine?
    private var commandsWired = false
    private var title = ""
    private var episodeLabel = ""
    private var lastReportedSecond = -1
    /// 本页会话是否仍在（begin 置真、end 置假）：
    /// end 后迟到的进度/播放态 update 不许把锁屏
    /// 正在播放信息再写回来（播完/退页岛须消失）
    private var sessionActive = false
    /// 最近一次已上报的播放态/总长（去重判据）：
    /// 不拿 activity.content.state 比——Activity
    /// 更新是异步的，同秒内暂停→播放时它还是旧值，
    /// 第二次翻转会被同秒去重吞掉、岛冻在暂停态
    private var lastReportedIsPlaying: Bool?
    private var lastReportedDuration: Double?
    /// 点岛回播认领时刻（日记 311）：导航栈/页签里
    /// 残留的多个播放页会同时收到同一次
    /// lvguo://now-playing（同秒刷 10 条不同剧名），
    /// 全局只许第一个合格页面认领，其余静默落空
    private static var lastIslandReturnClaimAt: Date?
    /// 后台 begin 挂起：Live Activity 只能在前台
    /// request，后台记 pending、回前台经 update 补 begin
    private var pendingBegin: (title: String, episodeLabel: String)?
    /// update 串行化：Activity.update 异步并发会乱序
    /// 落地（旧 state 盖新），在途时只合并最新 state
    private var activityUpdateTask: Task<Void, Never>?
    private var pendingActivityState:
        PlaybackActivityAttributes.ContentState?
    /// 上下集远程命令回调（181）：播放页注入，
    /// 锁屏/耳机上下集走会话切集；未注入时命令
    /// 禁用，不摆点了没反应的钮
    var onNextEpisode: (() -> Void)?
    var onPreviousEpisode: (() -> Void)?

    /// 点岛回播认领：2 秒内只放行一次
    static func claimIslandReturn() -> Bool {
        let now = Date()
        if let last = lastIslandReturnClaimAt,
           now.timeIntervalSince(last) < 2 {
            return false
        }
        lastIslandReturnClaimAt = now
        return true
    }

    func attach(engine: PlaybackEngine) {
        self.engine = engine
    }

    /// 播放页开始播放：起活动 + 正在播放 + 远程命令
    func begin(title: String, episodeLabel: String) {
        sessionActive = true
        // 活动已被用户划掉/系统结束时手里的引用还
        // 在，但它已是死活动：复用它 update 永远落
        // 空、岛再也不回来——先摘掉走新建
        if let activity,
           activity.activityState == .ended
            || activity.activityState == .dismissed {
            self.activity = nil
        }
        // 同剧已有活动只更新不重建：后台重建 Live
        // Activity 可能被系统拒绝，先 end 再 begin 会
        // 把岛弄丢（小窗关闭/回前台恢复路径）
        if activity != nil, self.title == title {
            self.episodeLabel = episodeLabel
            lastReportedSecond = -1
            wireRemoteCommands()
            update(
                isPlaying: engine?.isPlaying ?? true,
                elapsed: engine?.currentTime ?? 0,
                duration: engine?.duration ?? 0,
                episodeLabel: episodeLabel
            )
            return
        }
        // 后台不 request 新活动（系统会拒且旧岛已被
        // end 的话岛就此丢失）：记 pending，回前台
        // update 时补 begin；锁屏正在播放照常维护
        guard UIApplication.shared.applicationState == .active
        else {
            pendingBegin = (title: title, episodeLabel: episodeLabel)
            self.title = title
            self.episodeLabel = episodeLabel
            wireRemoteCommands()
            updateNowPlaying(
                isPlaying: engine?.isPlaying ?? true,
                elapsed: engine?.currentTime ?? 0,
                duration: engine?.duration ?? 0
            )
            DiaryStore.shared.add(
                "灵动岛活动挂起：后台不新建，回前台补开始")
            return
        }
        pendingBegin = nil
        self.title = title
        self.episodeLabel = episodeLabel
        lastReportedSecond = -1
        lastReportedIsPlaying = true
        lastReportedDuration = 0
        wireRemoteCommands()
        updateNowPlaying(isPlaying: true, elapsed: 0, duration: 0)
        // 旧活动先留着：新活动 request 成功后才 end
        // 旧的，request 失败旧岛还在，不至于岛全丢
        let staleActivities =
            Activity<PlaybackActivityAttributes>.activities
        let previousActivity = activity
        guard ActivityAuthorizationInfo().areActivitiesEnabled
        else {
            // 埋点（2.3.0，未证实清单 3）：系统关了实时
            // 活动时岛无从出现，留行以便与「岛消失」区分
            DiaryStore.shared.add(
                "灵动岛活动未开始：系统实时活动未开启")
            return
        }
        let attributes = PlaybackActivityAttributes(
            dramaTitle: title
        )
        let state = PlaybackActivityAttributes.ContentState(
            isPlaying: true, episodeLabel: episodeLabel,
            progress: 0
        )
        // 埋点（2.3.0，未证实清单 3）：begin 成败落行——
        // 后台先 end 旧活动再请求新活动，请求失败时旧
        // 岛已灭、新岛未生（症状 5 H3），无行则无从取证
        do {
            let created = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: nil)
            )
            activity = created
            for stale in staleActivities where stale.id != created.id {
                Task {
                    await stale.end(nil, dismissalPolicy: .immediate)
                }
            }
            DiaryStore.shared.add(
                "灵动岛活动已开始：《\(title)》\(episodeLabel)")
        } catch {
            // request 失败保留旧活动，不 end 它
            activity = previousActivity
            DiaryStore.shared.add(
                "灵动岛活动开始失败（保留旧活动）：\(error.localizedDescription)")
        }
    }

    /// 状态同步（播放页在秒数/集数/播放态变化时调
    /// 用）：同一秒内的重复调用忽略，避免高频刷新
    func update(
        isPlaying: Bool, elapsed: Double, duration: Double,
        episodeLabel: String
    ) {
        guard sessionActive else { return }
        // 回前台补 begin：后台挂起的新活动在前台
        // update 到达时补上（begin 内部会 update 一次）
        if let pending = pendingBegin,
           UIApplication.shared.applicationState == .active {
            pendingBegin = nil
            // 后台挂起时已把 title 写成新剧名，补 begin
            // 前清掉，防同剧名早退把旧活动误认成新活动
            self.title = ""
            begin(title: pending.title, episodeLabel: pending.episodeLabel)
            return
        }
        let second = safeSecondsInt(elapsed)
        let episodeChanged = episodeLabel != self.episodeLabel
        let playingChanged = lastReportedIsPlaying != isPlaying
        // 总长后到（装载完成才知）也要放行：同秒内
        // 总长从 0 变实值被吞的话，锁屏无总长、岛
        // 进度为 0，要等下一秒才自愈
        let durationChanged = duration.isFinite
            && lastReportedDuration != duration
        // build263 灵动岛节流：纯进度 update 5 秒
        // 一次（旧版每 tick/每秒都 update 岛 +
        // NowPlaying，与播放同抢主线程）；播放态/
        // 集数/总长变化即时放行，seek 大跳（进度
        // 差≥5 秒）也即时
        let progressOnly = !episodeChanged
            && !playingChanged && !durationChanged
        if progressOnly,
           lastReportedSecond >= 0,
           abs(second - lastReportedSecond) < 5 {
            return
        }
        guard episodeChanged || playingChanged || durationChanged
                || second != lastReportedSecond
        else { return }
        lastReportedSecond = second
        lastReportedIsPlaying = isPlaying
        lastReportedDuration = duration
        self.episodeLabel = episodeLabel
        updateNowPlaying(
            isPlaying: isPlaying, elapsed: elapsed,
            duration: duration
        )
        // 埋点（2.3.0，未证实清单 3）：只记播放态/集数
        // 变化的更新（每秒进度 tick 不记，防刷屏）；无
        // 进行中活动时更新无处可去也留一行
        if playingChanged || episodeChanged {
            if activity == nil {
                DiaryStore.shared.add(
                    "灵动岛更新跳过：无进行中活动"
                        + "（播放态 \(isPlaying ? "播放" : "暂停")"
                        + " · \(episodeLabel)）"
                )
            } else {
                DiaryStore.shared.add(
                    "灵动岛更新：播放态 \(isPlaying ? "播放" : "暂停")"
                        + " · \(episodeLabel)"
                )
            }
        }
        guard let activity else { return }
        let progress = duration > 0 && duration.isFinite
            && elapsed.isFinite
            ? min(max(elapsed / duration, 0), 1) : 0
        let state = PlaybackActivityAttributes.ContentState(
            isPlaying: isPlaying, episodeLabel: episodeLabel,
            progress: progress
        )
        // 串行+合并最新：在途 update 未落地时只记最
        // 新 state，落地后补发一次，不并发乱序
        if activityUpdateTask != nil {
            pendingActivityState = state
            return
        }
        activityUpdateTask = Task { [weak self] in
            var current: PlaybackActivityAttributes.ContentState?
                = state
            while let next = current {
                await activity.update(
                    ActivityContent(state: next, staleDate: nil)
                )
                guard let self else { return }
                current = self.pendingActivityState
                self.pendingActivityState = nil
                if current == nil {
                    self.activityUpdateTask = nil
                }
            }
        }
    }

    /// 终局失败/停播同步（2.3.0，症状 4 H4、症状 5 H1）：
    /// 失败或终局停播时岛必须立即变暂停态，不能等下一
    /// 秒 currentTime 变化才刷新（currentTime 冻住即岛
    /// 冻住）。会话已结束时不做任何事（页已退出、
    /// 活动已收，不把锁屏正在播放信息再写回来）
    func markPaused() {
        // 判据是会话在不在、不是活动在不在：系统关
        // 了实时活动时 activity 为空，但锁屏正在播
        // 放仍在写，终局失败同样要把它置暂停
        guard let engine, sessionActive else { return }
        update(
            isPlaying: false, elapsed: engine.currentTime,
            duration: engine.duration,
            episodeLabel: episodeLabel
        )
    }

    /// 播放页退出：收活动、清正在播放、摘远程命令
    func end() {
        // 先关会话门：end 后迟到的 update/markPaused
        // 一律落空，不把已收掉的岛/锁屏信息写回来
        sessionActive = false
        pendingBegin = nil
        pendingActivityState = nil
        activityUpdateTask?.cancel()
        activityUpdateTask = nil
        lastReportedIsPlaying = nil
        lastReportedDuration = nil
        if let activity {
            // 埋点（2.3.0，未证实清单 3）：end 成败与去
            // 向落行——岛「消失」还是「冻住」靠它区分
            DiaryStore.shared.add(
                "灵动岛活动已结束：《\(title)》\(episodeLabel)")
            let state = activity.content.state
            Task {
                await activity.end(
                    ActivityContent(state: state, staleDate: nil),
                    dismissalPolicy: .immediate
                )
            }
            self.activity = nil
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        // 远程命令一并禁用+摘除（181）：旧版 end
        // 只摘 target，命令 isEnabled 还真，锁屏
        // 残留可点但无反应的控件
        unwireRemoteCommands()
    }

    /// 非主 actor 上下文收尾（183 编译修复）：
    /// 托管方 PlaybackKeepAlive 未做主 actor 隔离，
    /// 其退小窗/关窗回调里直接调 end() 报主 actor
    /// 隔离错误。切回主 actor 异步执行同一收尾，
    /// 强引用留到任务跑完，岛/锁屏/远程命令照常清
    nonisolated func endFromNonisolatedContext() {
        Task { @MainActor in self.end() }
    }

    // MARK: - 正在播放与远程命令

    private func updateNowPlaying(
        isPlaying: Bool, elapsed: Double, duration: Double
    ) {
        // 净化（181）：inf/NaN 进 NowPlaying 会让
        // 锁屏进度推算异常
        let elapsed = sanitizedSeconds(elapsed)
        let duration = sanitizedSeconds(duration)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: episodeLabel,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            // 速率如实写引擎当前倍速（2.3.5，Q6）：旧版
            // 写死 isPlaying ? 1.0 : 0.0，3 倍速时锁屏
            // 显示的速率/进度推算与实际不符；engine 为
            // 空时回退 1.0（begin 阶段引擎恒已 attach）
            MPNowPlayingInfoPropertyPlaybackRate:
                isPlaying ? Double(engine?.playbackRate ?? 1.0) : 0.0,
            MPNowPlayingInfoPropertyIsLiveStream: false,
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func wireRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        // 上下集可用性随回调注入刷新（181）：已
        // wire 时也要更新 isEnabled
        center.nextTrackCommand.isEnabled =
            onNextEpisode != nil
        center.previousTrackCommand.isEnabled =
            onPreviousEpisode != nil
        guard !commandsWired else { return }
        commandsWired = true
        center.playCommand.addTarget(
            self, action: #selector(handlePlay)
        )
        center.pauseCommand.addTarget(
            self, action: #selector(handlePause)
        )
        center.togglePlayPauseCommand.addTarget(
            self, action: #selector(handleToggle)
        )
        center.changePlaybackPositionCommand.addTarget(
            self, action: #selector(handleSeek)
        )
        // 远程命令补齐（181）：上下集/快进快退/
        // 倍速旧版全缺，锁屏与耳机只能播停拖进度
        center.nextTrackCommand.addTarget(
            self, action: #selector(handleNext)
        )
        center.previousTrackCommand.addTarget(
            self, action: #selector(handlePrevious)
        )
        center.skipForwardCommand.addTarget(
            self, action: #selector(handleSkipForward)
        )
        center.skipBackwardCommand.addTarget(
            self, action: #selector(handleSkipBackward)
        )
        center.skipForwardCommand.preferredIntervals =
            [NSNumber(value: 15)]
        center.skipBackwardCommand.preferredIntervals =
            [NSNumber(value: 15)]
        center.changePlaybackRateCommand.addTarget(
            self, action: #selector(handleRate)
        )
        center.changePlaybackRateCommand.supportedPlaybackRates =
            [0.5, 0.75, 1.0, 1.25, 1.5, 2.0].map {
                NSNumber(value: $0)
            }
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
        center.skipForwardCommand.isEnabled = true
        center.skipBackwardCommand.isEnabled = true
        center.changePlaybackRateCommand.isEnabled = true
    }

    private func unwireRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        // 先禁用再摘 target（181）：PiP 关闭/退页
        // 后锁屏不残留可点控件
        center.playCommand.isEnabled = false
        center.pauseCommand.isEnabled = false
        center.togglePlayPauseCommand.isEnabled = false
        center.changePlaybackPositionCommand.isEnabled = false
        center.nextTrackCommand.isEnabled = false
        center.previousTrackCommand.isEnabled = false
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        center.changePlaybackRateCommand.isEnabled = false
        guard commandsWired else { return }
        commandsWired = false
        center.playCommand.removeTarget(self)
        center.pauseCommand.removeTarget(self)
        center.togglePlayPauseCommand.removeTarget(self)
        center.changePlaybackPositionCommand.removeTarget(self)
        center.nextTrackCommand.removeTarget(self)
        center.previousTrackCommand.removeTarget(self)
        center.skipForwardCommand.removeTarget(self)
        center.skipBackwardCommand.removeTarget(self)
        center.changePlaybackRateCommand.removeTarget(self)
    }

    @objc private func handlePlay(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        guard sessionActive else { return .commandFailed }
        engine?.playFromUserCommand()
        return .success
    }

    @objc private func handlePause(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        guard sessionActive else { return .commandFailed }
        engine?.pause()
        return .success
    }

    @objc private func handleToggle(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        guard sessionActive, let engine else { return .commandFailed }
        if engine.isPlaying {
            engine.pause()
        } else {
            engine.playFromUserCommand()
        }
        return .success
    }

    @objc private func handleSeek(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        guard sessionActive,
              let positionEvent = event
                as? MPChangePlaybackPositionCommandEvent
        else { return .commandFailed }
        engine?.seek(to: positionEvent.positionTime)
        return .success
    }

    @objc private func handleNext(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        guard sessionActive, let onNextEpisode
        else { return .commandFailed }
        onNextEpisode()
        return .success
    }

    @objc private func handlePrevious(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        guard sessionActive, let onPreviousEpisode
        else { return .commandFailed }
        onPreviousEpisode()
        return .success
    }

    @objc private func handleSkipForward(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        guard sessionActive, let engine
        else { return .commandFailed }
        let interval = (event as? MPSkipIntervalCommandEvent)?
            .interval ?? 15
        engine.seek(to: engine.currentTime + interval)
        return .success
    }

    @objc private func handleSkipBackward(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        guard sessionActive, let engine
        else { return .commandFailed }
        let interval = (event as? MPSkipIntervalCommandEvent)?
            .interval ?? 15
        engine.seek(to: engine.currentTime - interval)
        return .success
    }

    @objc private func handleRate(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        guard sessionActive, let engine,
              let rateEvent = event
                as? MPChangePlaybackRateCommandEvent,
              rateEvent.playbackRate.isFinite,
              rateEvent.playbackRate > 0
        else { return .commandFailed }
        engine.playbackRate = rateEvent.playbackRate
        return .success
    }
}
