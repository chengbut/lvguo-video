import SwiftUI
import UIKit

/// 全界面原生左侧向右滑返回（用户定）：
/// 1. 导航栈页面：确保 UINavigationController 的
///    interactivePopGestureRecognizer 启用（自定义
///    导航栏/隐藏栏时系统有时会关掉它）；
/// 2. fullScreenCover 页面（播放页/资源页）：系统没有
///    左滑返回，补一个左边缘手势，滑过阈值即 dismiss，
///    边缘手势优先于页面内横滑（播放手势）。
struct EdgeSwipeBackModifier: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    /// true = 本页是 fullScreenCover 呈现，需要边缘手势；
    /// false = 只保导航栈系统手势
    var coverDismiss: Bool = false
    /// 手势真关页前回调（222 网页播放记关页
    /// 原因用），其余页面不传、行为不变
    var onDismiss: (() -> Void)? = nil

    func body(content: Content) -> some View {
        content.background(
            EdgeSwipeBackInstaller(
                coverDismiss: coverDismiss,
                onDismiss: {
                    onDismiss?()
                    dismiss()
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
    }
}

extension View {
    /// 导航栈内页面：恢复系统左滑返回
    func nativeSwipeBack() -> some View {
        modifier(EdgeSwipeBackModifier())
    }

    /// fullScreenCover 页面：左边缘右滑关闭
    func coverSwipeBack(
        onDismiss: (() -> Void)? = nil
    ) -> some View {
        modifier(EdgeSwipeBackModifier(
            coverDismiss: true, onDismiss: onDismiss))
    }
}

private struct EdgeSwipeBackInstaller: UIViewControllerRepresentable {
    var coverDismiss: Bool
    var onDismiss: () -> Void

    func makeUIViewController(context: Context) -> InstallerVC {
        let vc = InstallerVC()
        vc.coverDismiss = coverDismiss
        vc.onDismiss = onDismiss
        return vc
    }

    func updateUIViewController(_ vc: InstallerVC, context: Context) {
        vc.coverDismiss = coverDismiss
        vc.onDismiss = onDismiss
        vc.installIfNeeded()
        // push 后根视图更新时补启用（节流在内）
        InstallerVC.enablePopGestures()
    }

    final class InstallerVC: UIViewController,
        UIGestureRecognizerDelegate {
        var coverDismiss = false
        var onDismiss: (() -> Void)?
        private var edgeGesture: UIScreenEdgePanGestureRecognizer?
        private weak var installedOn: UIView?

        deinit {
            if let edgeGesture {
                installedOn?.removeGestureRecognizer(
                    edgeGesture)
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            installIfNeeded()
            Self.enablePopGestures()
        }

        func installIfNeeded() {
            // coverDismiss 关闭即卸载旧手势，
            // 不留幽灵边缘手势继续吞触摸/误关页
            guard coverDismiss else {
                uninstall()
                return
            }
            guard let hostView = parent?.view
                    ?? view.superview,
                  installedOn !== hostView else { return }
            uninstall()
            let gesture = UIScreenEdgePanGestureRecognizer(
                target: self, action: #selector(handleEdge(_:))
            )
            gesture.edges = .left
            gesture.delegate = self
            // 不吞左缘点按：触摸照常送达页面控件，
            // 滑不够阈值松手点按不白吃；边缘区
            // 本身即系统窄区（约 20pt），不扩大
            gesture.cancelsTouchesInView = false
            gesture.delaysTouchesBegan = false
            gesture.delaysTouchesEnded = false
            hostView.addGestureRecognizer(gesture)
            edgeGesture = gesture
            installedOn = hostView
        }

        private func uninstall() {
            installedOn?.transform = .identity
            if let edgeGesture {
                installedOn?.removeGestureRecognizer(
                    edgeGesture)
            }
            edgeGesture = nil
            installedOn = nil
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if isBeingDismissed
                || parent?.isBeingDismissed == true {
                uninstall()
            }
        }

        @objc private func handleEdge(
            _ gesture: UIScreenEdgePanGestureRecognizer
        ) {
            let view = gesture.view
            let translation = gesture.translation(in: view).x
            switch gesture.state {
            case .changed:
                // 跟随反馈：页面随手指小幅右移，
                // 明确「正在滑回」而非无声吃手势
                let shift = min(max(translation, 0) * 0.35, 48)
                view?.transform = CGAffineTransform(
                    translationX: shift, y: 0)
            case .ended, .cancelled, .failed:
                view?.transform = .identity
                guard gesture.state == .ended else { return }
                let velocity = gesture.velocity(in: view).x
                if translation > 80
                    || (translation > 24 && velocity > 600) {
                    onDismiss?()
                }
            default:
                break
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            false
        }

        /// 启用当前窗口各导航栈的系统左滑返回：
        /// 只对栈深 >1 的栈启用，绝不清 delegate
        /// ——SwiftUI 的 delegate 负责根页/转场期
        /// 拦截，清掉会让根页也能滑、转场中误弹。
        /// 节流防 SwiftUI 高频 update 反复遍历
        private static var lastEnableAt: Date = .distantPast

        static func enablePopGestures() {
            let now = Date()
            guard now.timeIntervalSince(lastEnableAt) > 0.5
            else { return }
            lastEnableAt = now
            for scene in UIApplication.shared.connectedScenes {
                guard let windowScene = scene as? UIWindowScene
                else { continue }
                for window in windowScene.windows {
                    enable(in: window.rootViewController)
                }
            }
        }

        private static func enable(in vc: UIViewController?) {
            guard let vc else { return }
            if let nav = vc as? UINavigationController,
               nav.viewControllers.count > 1 {
                nav.interactivePopGestureRecognizer?
                    .isEnabled = true
            }
            for child in vc.children { enable(in: child) }
            enable(in: vc.presentedViewController)
        }
    }
}
