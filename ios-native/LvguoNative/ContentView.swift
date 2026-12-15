import SwiftUI
import UIKit

/// 标签选中态（修复轮 18）：TabView 的 selection 提
/// 成共享对象注入环境——推荐流靠它感知「切到其他
/// 标签页」来暂停（TabView 切标签不触发子页的
/// onDisappear，这是唯一可靠信号）。只有推荐流读它
final class TabSelectionStore: ObservableObject {
    @Published var selected: Int
    static let home = 0
    static let history = 1
    static let favorites = 2
    static let downloads = 3
    static let mine = 4

    /// 初始页签由 App 在启动时按「打开应用时显示
    /// 收藏页」开关传入（2.2.21）：StateObject 在
    /// 首帧前就带着正确值创建，不许先闪首页再跳
    init(initial: Int = 0) {
        selected = initial
    }
}

/// 根视图：5 页 TabView。iOS 26 上 TabView 自带原生液态玻璃底栏，无需任何模拟。
/// 外观设置在此全局生效：主题模式 → preferredColorScheme、
/// 主题色板种子色 → 全局 tint、纯黑深色 → 窗口底色、
/// 「在主页底栏显示历史」→ 历史页签的显隐、
/// 「打开应用时显示收藏页」→ 启动初始页签（首页/收藏）。
struct ContentView: View {
    @EnvironmentObject private var appearance: AppearanceStore
    @StateObject private var tabSelection: TabSelectionStore

    /// initialTab 只在启动时由 App 传入一次（见
    /// TabSelectionStore.init 的注释）；运行中切页
    /// 只改 tabSelection.selected，不走这里
    init(initialTab: Int = 0) {
        _tabSelection = StateObject(
            wrappedValue: TabSelectionStore(initial: initialTab)
        )
    }

    var body: some View {
        TabView(selection: $tabSelection.selected) {
            HomeView()
                .tabItem { Label("首页", systemImage: "house.fill") }
                .tag(TabSelectionStore.home)
            if appearance.historyTab {
                HistoryView()
                    .tabItem {
                        Label("历史", systemImage: "clock.arrow.circlepath")
                    }
                    .tag(TabSelectionStore.history)
            }
            // 收藏页签（2.2.21，用户定）：底栏 2 号位
            // 原资源页签改放收藏（HistoryView 锁定模
            // 式，只显示收藏）；资源页移进「我的」
            //（见 MineView 的资源入口行）
            HistoryView(lockedFavoritesOnly: true)
                .tabItem { Label("收藏", systemImage: "star.fill") }
                .tag(TabSelectionStore.favorites)
            DownloadsView()
                .tabItem { Label("下载", systemImage: "arrow.down.circle.fill") }
                .tag(TabSelectionStore.downloads)
            MineView()
                .tabItem { Label("我的", systemImage: "person.crop.circle.fill") }
                .tag(TabSelectionStore.mine)
        }
        .environmentObject(tabSelection)
        .nativeSwipeBack()
        // 底部导航栏左右滑切换相邻页签（用户定）：
        // 手势只挂在系统底栏上，不碰内容区滑动，
        // 与左边缘返回手势互不冲突；切换震动走
        // 下方 onChange 的 Haptics.selection()
        .background(
            TabBarSwipeInstaller(
                visibleTags: appearance.historyTab
                    ? [TabSelectionStore.home, TabSelectionStore.history,
                       TabSelectionStore.favorites,
                       TabSelectionStore.downloads, TabSelectionStore.mine]
                    : [TabSelectionStore.home, TabSelectionStore.favorites,
                       TabSelectionStore.downloads, TabSelectionStore.mine],
                selected: tabSelection.selected,
                onSwitch: { tabSelection.selected = $0 }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
        .tint(
            appearance.themeColor == .white
                ? Color.secondary : appearance.themeColor.seed
        )
        .preferredColorScheme(appearance.colorScheme)
        .onAppear { applyWindowBackground() }
        .onChange(of: appearance.pureBlack) { _, _ in
            applyWindowBackground()
        }
        .onChange(of: appearance.themeMode) { _, _ in
            applyWindowBackground()
        }
        // 状态一致：正停在历史页签时关掉历史页签，
        // selection 不能指向已不存在的 tag（会留空白页）
        .onChange(of: tabSelection.selected) { _, _ in
            Haptics.selection()
        }
        .onChange(of: appearance.historyTab) { _, shown in
            if !shown, tabSelection.selected == TabSelectionStore.history {
                tabSelection.selected = TabSelectionStore.home
            }
        }
    }

    /// 纯黑深色模式的窗口级落地：深色生效时把窗口底色压成
    /// 纯黑（系统列表等容器底色仍由 iOS 决定，见 README 对齐表）
    private func applyWindowBackground() {
        let dark = appearance.themeMode == "dark"
            || (appearance.themeMode == "system"
                && UITraitCollection.current.userInterfaceStyle == .dark)
        let color: UIColor = appearance.pureBlack && dark
            ? .black : .systemBackground
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.backgroundColor = color
            }
        }
    }
}

/// 底部导航栏横滑切换：把 UIPanGestureRecognizer
/// 挂到系统 UITabBar 上（iOS 26 液态玻璃底栏），
/// 左滑切下一个页签、右滑切上一个，边界停住不绕圈。
/// 只作用于底栏区域：内容区上下滑（推荐流）、
/// 左边缘右滑返回都不受影响。点按页签照常，
/// 横滑识别后取消底栏触摸，避免松手误选指下页签。
private struct TabBarSwipeInstaller: UIViewControllerRepresentable {
    var visibleTags: [Int]
    var selected: Int
    var onSwitch: (Int) -> Void

    func makeUIViewController(context: Context) -> InstallerVC {
        let vc = InstallerVC()
        vc.visibleTags = visibleTags
        vc.selected = selected
        vc.onSwitch = onSwitch
        return vc
    }

    func updateUIViewController(_ vc: InstallerVC, context: Context) {
        vc.visibleTags = visibleTags
        vc.selected = selected
        vc.onSwitch = onSwitch
        vc.installIfNeeded()
    }

    final class InstallerVC: UIViewController,
        UIGestureRecognizerDelegate {
        var visibleTags: [Int] = []
        var selected = 0
        var onSwitch: ((Int) -> Void)?
        private var panGesture: UIPanGestureRecognizer?
        private weak var installedOn: UITabBar?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            installIfNeeded()
        }

        func installIfNeeded() {
            guard let tabBar = findTabBar(),
                  installedOn !== tabBar else { return }
            if let panGesture {
                installedOn?.removeGestureRecognizer(panGesture)
            }
            let gesture = UIPanGestureRecognizer(
                target: self, action: #selector(handlePan(_:))
            )
            gesture.delegate = self
            gesture.cancelsTouchesInView = true
            tabBar.addGestureRecognizer(gesture)
            panGesture = gesture
            installedOn = tabBar
        }

        private func findTabBar() -> UITabBar? {
            var vc: UIViewController? = parent
            while let current = vc {
                if let tab = current as? UITabBarController {
                    return tab.tabBar
                }
                vc = current.parent
            }
            for scene in UIApplication.shared.connectedScenes {
                guard let windowScene = scene as? UIWindowScene
                else { continue }
                for window in windowScene.windows {
                    if let tab = Self.findTabBarController(
                        in: window.rootViewController
                    ) {
                        return tab.tabBar
                    }
                }
            }
            return nil
        }

        private static func findTabBarController(
            in vc: UIViewController?
        ) -> UITabBarController? {
            guard let vc else { return nil }
            if let tab = vc as? UITabBarController { return tab }
            for child in vc.children {
                if let found = findTabBarController(in: child) {
                    return found
                }
            }
            return findTabBarController(in: vc.presentedViewController)
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard gesture.state == .ended else { return }
            let translation = gesture.translation(in: gesture.view)
            let velocity = gesture.velocity(in: gesture.view)
            let step: Int
            if translation.x < -40 || velocity.x < -500 {
                step = 1
            } else if translation.x > 40 || velocity.x > 500 {
                step = -1
            } else {
                return
            }
            guard let index = visibleTags.firstIndex(of: selected)
            else { return }
            let target = index + step
            guard visibleTags.indices.contains(target) else { return }
            onSwitch?(visibleTags[target])
        }

        /// 只认横向为主的滑动，纵向动作不抢
        func gestureRecognizerShouldBegin(
            _ gestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer
            else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.5
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }
}
