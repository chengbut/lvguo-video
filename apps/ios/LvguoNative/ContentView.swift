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
    static let follow = 3
    static let downloads = 3
    static let mine = 4
    static let search = 5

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
    @EnvironmentObject private var moduleStore: ModuleStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @StateObject private var tabSelection: TabSelectionStore
    @ObservedObject private var followBadge = FollowBadgeStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var badgeRefreshedAt: Date?

    /// initialTab 只在启动时由 App 传入一次（见
    /// TabSelectionStore.init 的注释）；运行中切页
    /// 只改 tabSelection.selected，不走这里
    init(initialTab: Int = 0) {
        _tabSelection = StateObject(
            wrappedValue: TabSelectionStore(initial: initialTab)
        )
    }

    /// 冷启动种子模式：短视频开关开固定推荐流，
    /// 首帧不闪网格
    private var seedStationMode: StationViewMode {
        // 源声明只网格（网飞猫）：冷启动首帧直接网格，
        // 不闪推荐流骨架
        if moduleStore.currentModule?.manifest?.gridOnlyHome == true
            || moduleStore.currentModule?.manifest?
                .hasOffHostPlayback == true {
            return .grid
        }
        if let manifest = moduleStore.currentModule?.manifest,
           manifest.hasShortVideoMode,
           settingsStore.moduleSwitch(
               manifest.id,
               key: manifest.shortVideoSettingKey,
               default: manifest.shortVideoDefault) {
            return .feed
        }
        return settingsStore.moduleHomeMode(
            moduleStore.currentSourceId
        ) == "grid" ? .grid : .feed
    }

    var body: some View {
        // 官方 Tab 声明（161）：iOS 26 液态玻璃
        // 底栏选中胶囊 + 独立搜索圆钮（role:.search
        // 系统单独成圆）+ 下滑收回/上滑弹回
        // （tabBarMinimizeBehavior .onScrollDown）。
        // 页签值与原 tag 完全一致，功能不变
        TabView(selection: $tabSelection.selected) {
            Tab("首页", systemImage: "house.fill",
                value: TabSelectionStore.home) {
                HomeView(
                    seedModuleId: moduleStore.currentModule != nil
                        ? moduleStore.currentSourceId : "",
                    seedMode: seedStationMode
                )
            }
            Tab("收藏", systemImage: "star.fill",
                value: TabSelectionStore.favorites) {
                HistoryView(merged: true)
            }
            Tab("追剧", systemImage: "heart.fill",
                value: TabSelectionStore.follow) {
                FollowView()
            }
            .badge(followBadge.updateCount)
            Tab("我的", systemImage: "person.crop.circle.fill",
                value: TabSelectionStore.mine) {
                MineView()
            }
            Tab(value: TabSelectionStore.search, role: .search) {
                NavigationStack {
                    SearchView()
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .environmentObject(tabSelection)
        .nativeSwipeBack()
        // 底部导航栏左右滑切换相邻页签（用户定）：
        // 手势只挂在系统底栏上，不碰内容区滑动，
        // 与左边缘返回手势互不冲突；切换震动走
        // 下方 onChange 的 Haptics.selection()
        .background(
            TabBarSwipeInstaller(
                // 5 Tab 全计入（181 合并核验）：旧版
                // 只给 4 个，底栏实际 5 个按钮（含独
                // 立搜索圆钮）时 buttons.count 守门
                // 恒不等，缩放/点按补发全失效
                visibleTags: [TabSelectionStore.home,
                    TabSelectionStore.favorites,
                    TabSelectionStore.follow,
                    TabSelectionStore.mine,
                    TabSelectionStore.search],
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
        .onAppear {
            applyWindowBackground()
            applyCompactTabBarAppearance()
        }
        .task(id: "\(moduleStore.currentSourceId)|\(moduleStore.revision(for: moduleStore.currentSourceId))") {
            await refreshFollowBadge()
        }
        // 回前台刷新角标（181：旧版只算当前源
        // 且回前台不刷新，切源还清零抹掉其它
        // 源更新数）。60 秒节流防频繁回前台
        // 扇出打各源；force=false 走源内节流
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            if let badgeRefreshedAt,
               Date().timeIntervalSince(badgeRefreshedAt)
                   < 60 {
                return
            }
            Task { await refreshFollowBadge() }
        }
        .onChange(of: appearance.pureBlack) { _, _ in
            applyWindowBackground()
        }
        .onChange(of: appearance.themeMode) { _, _ in
            applyWindowBackground()
        }
        // 状态一致：正停在历史页签时关掉历史页签，
        // selection 不能指向已不存在的 tag（会留空白页）
        .onChange(of: tabSelection.selected) { _, newValue in
            Haptics.selection()
            if newValue == TabSelectionStore.history {
                tabSelection.selected = TabSelectionStore.favorites
            }
        }
    }

    /// 追剧角标全源合并（181）：全部支持追剧
    /// 的源一起拉，同剧跨源（mergeKey）只算
    /// 一部；某源失败保留它上次的贡献不整批
    /// 清零——全源失败才不动旧角标
    @MainActor
    private func refreshFollowBadge() async {
        badgeRefreshedAt = Date()
        // 共存防重复（193）：与追剧页同目标
        // 构建，triple 已覆盖平台不双打官方
        let providers = FollowTargets.build(
            modules: moduleStore.modules,
            currentSourceId: moduleStore.currentSourceId,
            providerFor: { moduleStore.provider(for: $0) })
        guard !providers.isEmpty else {
            followBadge.updateCount = 0
            return
        }
        let results = await withTaskGroup(
            of: [FollowDramaItem]?.self
        ) { group in
            for target in providers {
                group.addTask {
                    let provider = target.provider
                    guard let result = await provider
                        .followList(
                            force: false,
                            accountId: target.accountId)
                    else { return nil }
                    return result.items.map { item in
                        var item = item
                        item.source = ModuleManifest
                            .canonicalModuleId(
                                source: provider.manifest.id,
                                platform: item.platform)
                        return item
                    }
                }
            }
            var collected: [[FollowDramaItem]?] = []
            for await entry in group {
                collected.append(entry)
            }
            return collected
        }
        let succeeded = results.compactMap { $0 }
        guard !succeeded.isEmpty else { return }
        // 部分源失败时角标只增不减到成功源的
        // 合并数以下：失败源的更新数未知，宁可
        // 保留旧角标下限，不误报已清
        let mergedCount = Set(
            succeeded.flatMap { $0 }
                .filter(\.hasUpdate)
                .map(\.mergeKey)).count
        followBadge.updateCount =
            succeeded.count < providers.count
            ? max(followBadge.updateCount, mergedCount)
            : mergedCount
    }

    /// 240 底栏缩小：系统液态玻璃胶囊外框尺寸由
    /// 系统决定，宿主能收的是内容——标题字号压到
    /// 9pt（图标/文字另有按钮基准缩放 0.92，见
    /// TabBarSwipeInstaller.applyScales），下滑收回
    /// （tabBarMinimizeBehavior）保持不变
    private func applyCompactTabBarAppearance() {
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        let font = UIFont.systemFont(ofSize: 9)
        for item in [
            appearance.stackedLayoutAppearance,
            appearance.inlineLayoutAppearance,
            appearance.compactInlineLayoutAppearance,
        ] {
            item.normal.titleTextAttributes = [.font: font]
            item.selected.titleTextAttributes = [.font: font]
        }
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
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
        let selectionChanged = vc.selected != selected
        vc.visibleTags = visibleTags
        vc.selected = selected
        vc.onSwitch = onSwitch
        vc.installIfNeeded()
        // 点按/横滑切换：选中按钮弹性缩放，外框不动
        if selectionChanged { vc.animateSelectionScale() }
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
            let gesture = TabBarPanGestureRecognizer(
                target: self, action: #selector(handlePan(_:))
            )
            gesture.delegate = self
            gesture.cancelsTouchesInView = true
            // 点按优先：begin 前不延迟按钮按下反馈；
            // 横向位移 15pt 内子类不喂 touchesMoved、
            // pan 停在 .possible 不取消按钮触摸，点按
            // 不被吃；满 15pt 且横向占优才 begin 横滑
            gesture.delaysTouchesBegan = false
            gesture.delaysTouchesEnded = true
            tabBar.addGestureRecognizer(gesture)
            panGesture = gesture
            installedOn = tabBar
            applyScales(progress: 0, animated: false)
        }

        /// 底栏内部按钮（系统私有子视图，按横坐标排序）。
        /// 只对按钮做 transform 缩放，不动底栏外框/布局。
        private func tabButtons() -> [UIView] {
            guard let tabBar = installedOn else { return [] }
            let buttons = tabBar.subviews.filter {
                $0 is UIControl
                    || String(describing: type(of: $0))
                        .contains("TabBarButton")
            }
            return buttons.sorted { $0.frame.minX < $1.frame.minX }
        }

        /// 与底栏实际按钮数对齐的标签表（181 合
        /// 并核验）：搜索圆钮在 iOS 26 可能不在
        /// tabBar 子视图里（按钮比标签少一个），
        /// 缩放/点按补发按去掉搜索的 4 钮对齐；
        /// 横滑切页仍按 5 标签走（含搜索）
        private func effectiveTags(
            buttonCount: Int
        ) -> [Int] {
            if buttonCount == visibleTags.count {
                return visibleTags
            }
            if buttonCount == visibleTags.count - 1 {
                return visibleTags.filter {
                    $0 != TabSelectionStore.search
                }
            }
            return []
        }

        /// 动态缩放（240 底栏缩小）：基准 0.92（图标/文字
        /// 整体收一档，系统胶囊外框尺寸系统管、不动），
        /// 选中放大到 0.92*1.08≈0.99；横滑进度中当前
        /// 按钮随进度收回 0.92、相邻目标按钮随进度
        /// 放大到 0.92*1.12，液态玻璃弹性感。
        /// progress: -1...1，负=左滑去下一个。
        func applyScales(progress: CGFloat, animated: Bool) {
            let buttons = tabButtons()
            let tags = effectiveTags(
                buttonCount: buttons.count)
            guard !tags.isEmpty,
                  let current = tags.firstIndex(
                      of: selected) else { return }
            let amount = min(abs(progress), 1)
            let target = progress < 0 ? current + 1 : current - 1
            let apply = {
                for (i, button) in buttons.enumerated() {
                    var scale: CGFloat = 0.92
                    if i == current {
                        scale = 0.92 * (1.08 - 0.08 * amount)
                    } else if i == target,
                              buttons.indices.contains(target) {
                        scale = 0.92 * (1 + 0.12 * amount)
                    }
                    button.transform = CGAffineTransform(
                        scaleX: scale, y: scale
                    )
                }
            }
            if animated {
                UIView.animate(
                    withDuration: 0.45, delay: 0,
                    usingSpringWithDamping: 0.55,
                    initialSpringVelocity: 0.6,
                    options: [.allowUserInteraction, .beginFromCurrentState],
                    animations: apply
                )
            } else {
                apply()
            }
        }

        /// 切换落定（239）：选中按钮先弹到 0.92*1.16
        /// 再弹性回到 0.92*1.08，其余回到 0.92。
        func animateSelectionScale() {
            let buttons = tabButtons()
            let tags = effectiveTags(
                buttonCount: buttons.count)
            guard !tags.isEmpty,
                  let current = tags.firstIndex(
                      of: selected) else { return }
            for (i, button) in buttons.enumerated() {
                let peak: CGFloat = i == current ? 0.92 * 1.16 : 0.92
                button.transform = CGAffineTransform(
                    scaleX: peak, y: peak
                )
            }
            applyScales(progress: 0, animated: true)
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
            let translation = gesture.translation(in: gesture.view)
            // 滑动中：相邻按钮随进度动态缩放，外框不动
            if gesture.state == .began
                || gesture.state == .changed {
                applyScales(
                    progress: max(-1, min(1, translation.x / 80)),
                    animated: false
                )
                return
            }
            // 只有 .ended（手指正常松开）才切页签；
            // .cancelled/.failed 是系统打断/判定失败，
            // 只弹性回位，不许拿打断当松手误切页签
            guard gesture.state == .ended else {
                if gesture.state == .cancelled
                    || gesture.state == .failed {
                    applyScales(progress: 0, animated: true)
                }
                return
            }
            let velocity = gesture.velocity(in: gesture.view)
            let step: Int
            if translation.x < -40 || velocity.x < -500 {
                step = 1
            } else if translation.x > 40 || velocity.x > 500 {
                step = -1
            } else {
                // 没滑够切换阈值：手势已 begin 并
                // cancelsTouchesInView 取消了按钮
                // 触摸，按松手位置 hit-test 页签
                // 补发点按，不吞这一次点按
                let location = gesture.location(
                    in: gesture.view)
                let buttons = tabButtons()
                let tags = effectiveTags(
                    buttonCount: buttons.count)
                if !tags.isEmpty,
                   let hit = buttons.firstIndex(where: {
                       $0.frame.insetBy(dx: -4, dy: -8)
                           .contains(location)
                   }), tags[hit] != selected {
                    onSwitch?(tags[hit])
                } else {
                    applyScales(progress: 0, animated: true)
                }
                return
            }
            guard let index = visibleTags.firstIndex(of: selected)
            else { return }
            let target = index + step
            guard visibleTags.indices.contains(target) else {
                applyScales(progress: 0, animated: true)
                return
            }
            onSwitch?(visibleTags[target])
        }

        /// 只认横向为主的滑动，纵向动作不抢
        func gestureRecognizerShouldBegin(
            _ gestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer
            else { return true }
            // 子类已保证横向位移满 15pt 才 begin，这里
            // 按位移方向复核，不再只看瞬时速度（被扣住
            // 的 touchesMoved 补喂后速度估算可能失真、
            // 误杀真横滑）；位移不够时回落速度判定
            let translation = pan.translation(in: pan.view)
            if abs(translation.x) >= 15 {
                return abs(translation.x)
                    > abs(translation.y) * 1.2
            }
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

/// 底栏横滑专用 pan：横向位移满 15pt 且横向占优
/// 前不把 touchesMoved 喂给 pan 本体，手势停在
/// .possible、cancelsTouchesInView 不触发——手指
/// 点按时轻微漂移（旧版 pan 约 10pt 即 begin 并
/// 取消按钮触摸，位移 <40 又不切页签，点按被
/// 吞）不再吃掉页签点按；滑够门槛才 begin 横滑
/// 切页签，功能不变
private final class TabBarPanGestureRecognizer:
    UIPanGestureRecognizer {
    private var startLocation: CGPoint?

    override func touchesBegan(
        _ touches: Set<UITouch>, with event: UIEvent
    ) {
        startLocation = touches.first?.location(in: view)
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(
        _ touches: Set<UITouch>, with event: UIEvent
    ) {
        if state == .possible,
           let startLocation,
           let touch = touches.first {
            let location = touch.location(in: view)
            let dx = location.x - startLocation.x
            let dy = location.y - startLocation.y
            // 没滑够/纵向占优：不喂 pan，点按不取消
            guard abs(dx) >= 15,
                  abs(dx) > abs(dy) * 1.5 else { return }
        }
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(
        _ touches: Set<UITouch>, with event: UIEvent
    ) {
        startLocation = nil
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(
        _ touches: Set<UITouch>, with event: UIEvent
    ) {
        startLocation = nil
        super.touchesCancelled(touches, with: event)
    }

    override func reset() {
        startLocation = nil
        super.reset()
    }
}
