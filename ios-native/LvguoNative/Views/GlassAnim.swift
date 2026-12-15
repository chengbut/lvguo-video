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

/// 弹窗实体底（用户定：弹窗加深实体、不透）：
/// 所有 sheet 统一不透明深色底 + 深色外观，
/// 不再透出下层画面/文字，液态玻璃只留控件层。
enum SolidPopup {
    static let background = Color(
        red: 0.075, green: 0.075, blue: 0.095
    )
}

extension View {
    /// sheet 实体化：深色不透底 + 深色外观 +
    /// 列表自带底色让位给实体底
    func solidSheet() -> some View {
        self
            .scrollContentBackground(.hidden)
            .preferredColorScheme(.dark)
            .presentationBackground(SolidPopup.background)
    }
}
