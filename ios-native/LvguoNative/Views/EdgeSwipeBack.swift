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

    func body(content: Content) -> some View {
        content.background(
            EdgeSwipeBackInstaller(
                coverDismiss: coverDismiss,
                onDismiss: { dismiss() }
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
    func coverSwipeBack() -> some View {
        modifier(EdgeSwipeBackModifier(coverDismiss: true))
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
    }

    final class InstallerVC: UIViewController,
        UIGestureRecognizerDelegate {
        var coverDismiss = false
        var onDismiss: (() -> Void)?
        private var edgeGesture: UIScreenEdgePanGestureRecognizer?
        private var installedOn: UIView?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            installIfNeeded()
            Self.enablePopGestures()
        }

        func installIfNeeded() {
            guard coverDismiss,
                  let hostView = parent?.view ?? view.superview,
                  installedOn !== hostView else { return }
            if let edgeGesture {
                installedOn?.removeGestureRecognizer(edgeGesture)
            }
            let gesture = UIScreenEdgePanGestureRecognizer(
                target: self, action: #selector(handleEdge(_:))
            )
            gesture.edges = .left
            gesture.delegate = self
            // 边缘返回优先：其他横滑手势等它失败
            hostView.addGestureRecognizer(gesture)
            edgeGesture = gesture
            installedOn = hostView
        }

        @objc private func handleEdge(
            _ gesture: UIScreenEdgePanGestureRecognizer
        ) {
            guard gesture.state == .ended
                || gesture.state == .cancelled else { return }
            let view = gesture.view
            let translation = gesture.translation(in: view).x
            let velocity = gesture.velocity(in: view).x
            if translation > 80 || velocity > 600 {
                onDismiss?()
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            false
        }

        /// 遍历窗口层级启用所有导航控制器的系统左滑返回
        static func enablePopGestures() {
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
            if let nav = vc as? UINavigationController {
                nav.interactivePopGestureRecognizer?.isEnabled = true
                nav.interactivePopGestureRecognizer?.delegate = nil
            }
            for child in vc.children { enable(in: child) }
            enable(in: vc.presentedViewController)
        }
    }
}
