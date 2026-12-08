import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LvguoWidgetsBundle: WidgetBundle {
    var body: some Widget {
        PlaybackLiveActivity()
    }
}

/// 正在播放实时活动（修复轮 29）：锁屏横幅 +
/// 灵动岛展开/紧凑/最小三种形态。数据由主 App
/// 的 PlaybackActivityManager 推送（剧名固定，
/// 集数/播放态/进度随播随更）
struct PlaybackLiveActivity: Widget {
    /// 播放态图标（批次 D 去冗余：锁屏/展开/紧凑/最小
    /// 四处原先各写一份三元表达式，口径只留这一处）
    private func stateIcon(isPlaying: Bool) -> some View {
        Image(systemName: isPlaying
            ? "play.circle.fill" : "pause.circle.fill")
            .accessibilityLabel(isPlaying ? "正在播放" : "已暂停")
    }

    /// 进度钳制到 0...1（推送方异常值不撑坏进度条）
    private func clampedProgress(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(
            for: PlaybackActivityAttributes.self
        ) { context in
            // 锁屏横幅
            HStack(spacing: 12) {
                stateIcon(isPlaying: context.state.isPlaying)
                    .font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.dramaTitle)
                        .font(.headline)
                        .lineLimit(1)
                    Text(context.state.episodeLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                ProgressView(
                    value: clampedProgress(context.state.progress)
                )
                .accessibilityLabel("播放进度")
                .frame(width: 64)
            }
            .padding(16)
            // 点横幅回播放（2.3.0，症状 6）：widgetURL
            // 是 View 修饰符，挂在横幅根视图上；点横幅
            // 走 lvguo://now-playing，App 内播放页
            // onOpenURL 接住、回到播放页并补续播
            // （scheme 在主 App Info.plist 注册）
            .widgetURL(URL(string: "lvguo://now-playing"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    stateIcon(isPlaying: context.state.isPlaying)
                        .font(.title3)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.episodeLabel)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.attributes.dramaTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        ProgressView(
                            value: clampedProgress(
                                context.state.progress
                            )
                        )
                        .accessibilityLabel("播放进度")
                    }
                }
            } compactLeading: {
                stateIcon(isPlaying: context.state.isPlaying)
            } compactTrailing: {
                Text(context.state.episodeLabel)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: 48)
            } minimal: {
                stateIcon(isPlaying: context.state.isPlaying)
            }
            // 点岛回播放（2.3.0，症状 6）：同上，挂在
            // 灵动岛根视图上。此前岛是纯展示、点岛只把
            // App 带到前台。
            .widgetURL(URL(string: "lvguo://now-playing"))
        }
    }
}
