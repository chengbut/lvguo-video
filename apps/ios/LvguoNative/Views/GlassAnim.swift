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

/// 卡片/入口行按压反馈（与安卓 GlassCard 同口径：
/// 按下缩 0.98、springSnappy 回弹）：此前首页海报/
/// 网格卡与我的页入口全是 .plain，点按零反馈、像
/// 没生效。只动 scale/opacity 合成层，不触发重排；
/// reduceMotion 时不缩放、只留轻微透明度变化
struct CardPressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(
                isEnabled && configuration.isPressed
                    && !reduceMotion ? 0.98 : 1
            )
            .opacity(
                isEnabled && configuration.isPressed
                    ? 0.92 : 1
            )
            .animation(
                reduceMotion ? nil : GlassAnim.select,
                value: configuration.isPressed
            )
    }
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

/// 中性液态玻璃卡（参考图口径）：灰白实体、
/// 细亮边 + 柔影，去蓝紫；深色下灰黑实体。
/// 样图规格（build248）：深色页底 #000、卡片
/// #1c1c1e、圆角 18；浅色走系统分组底/白卡。
/// 内容层实体卡（HIG：玻璃只留浮层控件），
/// 不再每卡玻璃采样，长列表滚动不重采样
enum SampleStyle {
    static let cardRadius: CGFloat = 18
    static func pageBackground(dark: Bool) -> Color {
        dark ? .black : Color(.systemGroupedBackground)
    }
    static func cardBackground(dark: Bool) -> Color {
        dark
            ? Color(red: 0x1c / 255, green: 0x1c / 255,
                    blue: 0x1c / 255)
            : Color(.secondarySystemGroupedBackground)
    }
}

struct LiquidGlassCard: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var cornerRadius: CGFloat = SampleStyle.cardRadius

    func body(content: Content) -> some View {
        let dark: Bool = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        return content
            .background(
                SampleStyle.cardBackground(dark: dark),
                in: shape)
            .overlay {
                shape.stroke(
                    Color.primary.opacity(dark ? 0.08 : 0.05),
                    lineWidth: 0.5)
            }
    }
}

private struct NeutralPageBackground: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background(
            SampleStyle.pageBackground(dark: scheme == .dark)
                .ignoresSafeArea())
    }
}

extension View {
    func liquidGlassCard(
        cornerRadius: CGFloat = SampleStyle.cardRadius
    ) -> some View {
        modifier(LiquidGlassCard(cornerRadius: cornerRadius))
    }

    /// 样图页底：深色纯黑 #000，浅色系统分组底
    func neutralPageBackground() -> some View {
        modifier(NeutralPageBackground())
    }
}
