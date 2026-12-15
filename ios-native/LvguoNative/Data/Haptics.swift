import Foundation
import UIKit

/// 震动反馈统一封装（用户定）：滑动不接入震动，
/// 其余交互（点击/选中/弹窗/成功失败）都震；
/// 设置里有开关 + 强度无极调节（0-100%）。
/// 开关/强度由 AppearanceStore 保存时同步到这里
/// （与 ProxySettings 同口径的线程安全快照），
/// 各调用点只调分级方法、不各自读设置。
/// selection/notification 发生器没有强度参数，
/// 一律改用 impact 分级 + impactOccurred(intensity:)
/// 按强度缩放，滑杆调到多少就震多少。
enum Haptics {
    private static let lock = NSLock()
    private static var enabled = true
    private static var intensity = 0.8
    /// 发生器必须常驻并 prepare：临时创建后立即
    /// impactOccurred、随即释放，真机上经常无感
    /// （用户反馈震动没实际作用的根因）。
    private static var generators:
        [UIImpactFeedbackGenerator.FeedbackStyle:
            UIImpactFeedbackGenerator] = [:]

    static func update(enabled: Bool, intensity: Double) {
        lock.lock()
        self.enabled = enabled
        self.intensity = min(1, max(0, intensity))
        lock.unlock()
    }

    private static var current: (enabled: Bool, intensity: Double) {
        lock.lock()
        defer { lock.unlock() }
        return (enabled, intensity)
    }

    /// 普通点击（按钮/弹窗出现/播放暂停）：轻击
    static func tap() {
        fire(style: .medium, scale: 0.9)
    }

    /// 选中切换（分类/榜单胶囊、Tab、选集、收藏）：
    /// 比点击更脆更轻，对位 selection 的手感
    static func selection() {
        fire(style: .rigid, scale: 0.85)
    }

    /// 成功（登录/安装完成）：中击满强度
    static func success() {
        fire(style: .medium, scale: 1)
    }

    /// 失败（登录/安装失败）：重击满强度
    static func error() {
        fire(style: .heavy, scale: 1)
    }

    /// 强度滑杆调节预览：按滑杆当前值直接震一次
    /// （这是调节预览，不是滑动手势接入）；
    /// 开关关时滑杆禁用、不会走到这里，仍守开关
    static func preview(intensity value: Double) {
        let state = current
        guard state.enabled else { return }
        let clamped = min(1, max(0, value))
        guard clamped > 0.01 else { return }
        DispatchQueue.main.async {
            let g = generator(style: .medium)
            g.impactOccurred(intensity: CGFloat(clamped))
            g.prepare()
        }
    }

    private static func generator(
        style: UIImpactFeedbackGenerator.FeedbackStyle
    ) -> UIImpactFeedbackGenerator {
        if let existing = generators[style] { return existing }
        let created = UIImpactFeedbackGenerator(style: style)
        created.prepare()
        generators[style] = created
        return created
    }

    private static func fire(
        style: UIImpactFeedbackGenerator.FeedbackStyle, scale: Double
    ) {
        let state = current
        guard state.enabled else { return }
        let value = state.intensity * scale
        guard value > 0.01 else { return }
        DispatchQueue.main.async {
            let g = generator(style: style)
            g.impactOccurred(intensity: CGFloat(value))
            g.prepare()
        }
    }
}
