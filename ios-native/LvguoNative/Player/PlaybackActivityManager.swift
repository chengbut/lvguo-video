import ActivityKit
import MediaPlayer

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

    func attach(engine: PlaybackEngine) {
        self.engine = engine
    }

    /// 播放页开始播放：起活动 + 正在播放 + 远程命令
    func begin(title: String, episodeLabel: String) {
        self.title = title
        self.episodeLabel = episodeLabel
        lastReportedSecond = -1
        wireRemoteCommands()
        updateNowPlaying(isPlaying: true, elapsed: 0, duration: 0)
        // 上一页残留的活动先收掉，避免叠两条
        for stale in Activity<PlaybackActivityAttributes>.activities {
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled
        else { return }
        let attributes = PlaybackActivityAttributes(
            dramaTitle: title
        )
        let state = PlaybackActivityAttributes.ContentState(
            isPlaying: true, episodeLabel: episodeLabel,
            progress: 0
        )
        activity = try? Activity.request(
            attributes: attributes,
            content: ActivityContent(state: state, staleDate: nil)
        )
    }

    /// 状态同步（播放页在秒数/集数/播放态变化时调
    /// 用）：同一秒内的重复调用忽略，避免高频刷新
    func update(
        isPlaying: Bool, elapsed: Double, duration: Double,
        episodeLabel: String
    ) {
        let second = Int(elapsed)
        let episodeChanged = episodeLabel != self.episodeLabel
        let playingChanged = activity.map {
            $0.content.state.isPlaying != isPlaying
        } ?? false
        guard episodeChanged || playingChanged
                || second != lastReportedSecond
        else { return }
        lastReportedSecond = second
        self.episodeLabel = episodeLabel
        updateNowPlaying(
            isPlaying: isPlaying, elapsed: elapsed,
            duration: duration
        )
        guard let activity else { return }
        let progress = duration > 0
            ? min(max(elapsed / duration, 0), 1) : 0
        let state = PlaybackActivityAttributes.ContentState(
            isPlaying: isPlaying, episodeLabel: episodeLabel,
            progress: progress
        )
        Task {
            await activity.update(
                ActivityContent(state: state, staleDate: nil)
            )
        }
    }

    /// 播放页退出：收活动、清正在播放、摘远程命令
    func end() {
        if let activity {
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
        unwireRemoteCommands()
    }

    // MARK: - 正在播放与远程命令

    private func updateNowPlaying(
        isPlaying: Bool, elapsed: Double, duration: Double
    ) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: episodeLabel,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate:
                isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyIsLiveStream: false,
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func wireRemoteCommands() {
        guard !commandsWired else { return }
        commandsWired = true
        let center = MPRemoteCommandCenter.shared()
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
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
    }

    private func unwireRemoteCommands() {
        guard commandsWired else { return }
        commandsWired = false
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(self)
        center.pauseCommand.removeTarget(self)
        center.togglePlayPauseCommand.removeTarget(self)
        center.changePlaybackPositionCommand.removeTarget(self)
    }

    @objc private func handlePlay(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        engine?.play()
        return .success
    }

    @objc private func handlePause(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        engine?.pause()
        return .success
    }

    @objc private func handleToggle(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        guard let engine else { return .commandFailed }
        if engine.isPlaying {
            engine.pause()
        } else {
            engine.play()
        }
        return .success
    }

    @objc private func handleSeek(
        _ event: MPRemoteCommandEvent
    ) -> MPRemoteCommandHandlerStatus {
        guard let positionEvent = event
                as? MPChangePlaybackPositionCommandEvent
        else { return .commandFailed }
        engine?.seek(to: positionEvent.positionTime)
        return .success
    }
}
