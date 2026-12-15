import SwiftUI

/// 界面动画统一参数（与播放页 controlsAnim/
/// panelAnim 同口径）：显隐走 easeInOut 0.22，
/// 选中/位移走适中 spring。Views 共用，避免各页
/// 各写一套曲线出现「有的瞬切有的慢动」。
/// 只用于状态切换/选中/弹窗内部显隐，不加到
/// 滚动与封面加载热路径。
enum GlassAnim {
    /// 显隐（四态切换、联想、面板内部状态）
    static let fade: Animation = .easeInOut(duration: 0.22)
    /// 选中/位移（分类/榜单/选季胶囊）
    static let select: Animation =
        .spring(response: 0.32, dampingFraction: 0.86)
}
