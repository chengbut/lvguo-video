import ActivityKit

/// 正在播放的实时活动（灵动岛 / 锁屏横幅）数据
/// 模型（修复轮 29）：App 侧负责启动与更新、小
/// 组件扩展侧负责渲染，同一份定义同时编进两个
/// target（工程文件里显式挂到扩展的 Sources）
struct PlaybackActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 是否正在播放（false = 已暂停）
        var isPlaying: Bool
        /// 当前集标签（如「第 18 集」）
        var episodeLabel: String
        /// 播放进度 0...1（时长未知时为 0）
        var progress: Double

        init(isPlaying: Bool, episodeLabel: String, progress: Double) {
            self.isPlaying = isPlaying
            // 标签截断：ActivityKit 状态有体积上限，长
            // 标题/异常标签不能把更新整包顶失败
            self.episodeLabel = Self.truncated(episodeLabel, limit: 64)
            // 进度钳制：时长未知/除零时上游可能给出
            // NaN/Inf/越界值，渲染层进度条会直接坏掉
            self.progress = progress.isFinite
                ? min(max(progress, 0), 1) : 0
        }

        static func truncated(_ text: String, limit: Int) -> String {
            text.count > limit ? String(text.prefix(limit)) + "…" : text
        }
    }

    /// 剧名（活动存续期不变，集数走 ContentState）
    var dramaTitle: String

    init(dramaTitle: String) {
        self.dramaTitle = ContentState.truncated(dramaTitle, limit: 120)
    }
}
