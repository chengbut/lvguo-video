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
    var body: some WidgetConfiguration {
        ActivityConfiguration(
            for: PlaybackActivityAttributes.self
        ) { context in
            // 锁屏横幅
            HStack(spacing: 12) {
                Image(systemName: context.state.isPlaying
                    ? "play.circle.fill" : "pause.circle.fill")
                    .font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.dramaTitle)
                        .font(.headline)
                        .lineLimit(1)
                    Text(context.state.episodeLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                ProgressView(
                    value: min(max(context.state.progress, 0), 1)
                )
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
                    Image(systemName: context.state.isPlaying
                        ? "play.circle.fill" : "pause.circle.fill")
                        .font(.title3)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.episodeLabel)
                        .font(.caption.weight(.semibold))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.attributes.dramaTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        ProgressView(
                            value: min(
                                max(context.state.progress, 0), 1
                            )
                        )
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isPlaying
                    ? "play.circle.fill" : "pause.circle.fill")
            } compactTrailing: {
                Text(context.state.episodeLabel)
                    .font(.caption2.weight(.semibold))
                    .frame(maxWidth: 48)
            } minimal: {
                Image(systemName: context.state.isPlaying
                    ? "play.circle.fill" : "pause.circle.fill")
            }
            // 点岛回播放（2.3.0，症状 6）：同上，挂在
            // 灵动岛根视图上。此前岛是纯展示、点岛只把
            // App 带到前台。
            .widgetURL(URL(string: "lvguo://now-playing"))
        }
    }
}
