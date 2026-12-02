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
    }

    /// 剧名（活动存续期不变，集数走 ContentState）
    var dramaTitle: String
}
