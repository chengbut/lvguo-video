import SwiftUI
import UIKit
// ios267 retrigger

/// 首页：当前模块的推荐流 / 分类网格（榜单、站源纯图标在页头，搜索在底栏）。
struct HomeView: View {
    @EnvironmentObject private var store: ModuleStore
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var blurState: CoverBlurState
    @EnvironmentObject private var tabSelection: TabSelectionStore
    /// CatTV 历史观看横卡数据源（build253）：只读
    /// 本机历史表，有真播放记录才出横卡区
    @EnvironmentObject private var historyStore: HistoryStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass)
    private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    /// 网格列宽：首页网格封面统一 16:9 横版大卡
    /// （老板定版；短剧竖屏在网格无原有例外逻辑，
    /// 短视频模式走推荐流不进网格），pad/电视或
    /// iPad 横屏最小列宽放宽到横卡尺寸，大字体
    /// 再放宽一档；手机走横版大卡列数设置
    private var gridMinimumWidth: CGFloat {
        if appearance.prefersLargeLayout
            || horizontalSizeClass == .regular {
            return dynamicTypeSize >= .accessibility1 ? 280 : 232
        }
        return dynamicTypeSize >= .accessibility1 ? 128 : 104
    }

    private var heroHeight: CGFloat {
        if appearance.prefersLargeLayout
            || horizontalSizeClass == .regular {
            return 280
        }
        return dynamicTypeSize >= .accessibility1 ? 260 : 232
    }

    /// 236 首页横版大块（主人参考图，与安卓 459 统一）：
    /// 手机全宽 16:9 海报 + 两列横版卡；pad/电视大
    /// 布局海报保持横滚小卡。网格封面另行统一
    /// 16:9（见 gridMinimumWidth 与 DramaCell 调用），
    /// 不再随大布局回落 2:3 竖卡
    private var isWideHome: Bool {
        !appearance.prefersLargeLayout
            && horizontalSizeClass != .regular
    }

    /// 首页网格列：手机横版大卡列数读首页推荐
    /// 设置（改动11，默认两列，可选三列），
    /// 宽列/大布局自适应不变
    private var homeGridColumns: [GridItem] {
        if isWideHome {
            return Array(
                repeating: GridItem(.flexible(), spacing: 12),
                count: settings.homeWideCardColumns)
        }
        return [GridItem(
            .adaptive(minimum: gridMinimumWidth), spacing: 12)]
    }

    private var homeGridRowSpacing: CGFloat { 18 }

    /// 强制网格竖卡（build255 网飞猫）：源声明
    /// 只网格（continuousFeed=false）时首页不
    /// 走推荐流、网格恒 2:3 竖卡——横屏/大布局
    /// 也不回落 16:9 横版大卡。只盖呈现不改
    /// 用户的展示设置，切走即恢复原设置
    private var forceVerticalGrid: Bool {
        store.currentModule?.manifest?.gridOnlyHome == true
    }

    /// 推荐区列（build253 CatTV）：手机竖屏竖卡
    /// 网格自适应最小 104（大字体 128，与原竖卡
    /// 网格同口径，约三列）；横屏/大布局保持横版
    /// 大卡列（homeGridColumns，含横卡列数设置）
    private func recommendColumns(
        catTV: Bool
    ) -> [GridItem] {
        if catTV {
            // build265 列数设置真生效：标准档竖卡
            // 最小 104（手机约三列，与原 CatTV
            // 同形不跳版），紧凑档 80（约四列）；
            // 横屏横版大卡同设置两列/三列。大字体
            // 两档各放宽一档保可读
            let compact = settings.homeWideCardColumns >= 3
            let minimum: CGFloat =
                dynamicTypeSize >= .accessibility1
                ? (compact ? 104 : 128)
                : (compact ? 80 : 104)
            return [GridItem(
                .adaptive(minimum: minimum),
                spacing: 12)]
        }
        return homeGridColumns
    }

    /// CatTV 区块横向边距：竖屏全宽滚动区内各
    /// 区块自带 16（Hero 全出血不带）；非 CatTV
    /// 外层已统一 16+安全区，区块不再叠加
    private func sectionPad(_ catTV: Bool) -> CGFloat {
        catTV ? 16 : 0
    }

    /// 网格封面降采样像素（build251）：手机横版卡
    /// 384、大布局横卡 540，与显示尺寸对齐；格子
    /// 与封面预取共用同一值——旧版预取恒 384，大
    /// 布局格子要 540 时缓存桶对不上、预取白做，
    /// 滚到还要重解码/重下载
    private var gridCoverPixelSize: CGFloat {
        // build265 分档对齐显示像素：手机两列横卡
        // 约 173pt@3x≈520px 取 540 档（旧 384
        // 放大发糊），三列紧凑约 111pt 取 384；
        // CatTV 竖卡高约 166pt@3x≈500 同取 540，
        // 紧凑四列竖卡取 384。大布局横卡 540。
        // 格子与预取共用同一值，缓存桶对号
        if !isWideHome { return 540 }
        return settings.homeWideCardColumns >= 3
            ? 384 : 540
    }

    /// 整类短剧（build265）：分类名带短剧、或
    /// 当前条目过半源标短剧时，网格走竖卡列
    /// ——短剧封面竖版，横版大卡 16:9 硬裁只剩
    /// 中间一条。只盖呈现不改设置，切类即恢复
    private var shortDramaGrid: Bool {
        if let name = categories.first(
            where: { $0.id == selectedCategory })?.name,
           name.contains("短剧") || name.contains("微短") {
            return true
        }
        let sample = items.prefix(20)
        guard sample.count >= 4 else { return false }
        return sample.filter(\.isShortDrama).count * 2
            > sample.count
    }
    /// 首页页头呈现的当前模块名字
    private var currentSourceName: String {
        store.currentModule?.name ?? "站源"
    }

    @State private var categories: [CatalogCategory] = []
    @State private var selectedCategory = ""

    @State private var items: [DramaItem] = []
    /// 网格最近可见条目下标（夜班精简）：封面预取
    /// 只预取可见区后约 30 条，不再全量预取把缓存
    /// 顶满、与播放抢带宽
    @State private var lastVisibleIndex = 0
    /// 当前条目所属模块（修复轮 31）：切源时凭它识别
    /// 并清掉旧源条目，防旧源内容顶着新源名字残留
    @State private var itemsModuleId = ""
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false
    @State private var loadingMore = false
    /// 下一页预拉缓存（网格加载优化）：第一页/每一页
    /// 到货后后台预拉下一页，滚到尾部直接拼上不转
    /// 圈；单路串行、只网格模式，不扇出打源
    @State private var prefetchedNextCategory = ""
    @State private var prefetchedNextPage = 0
    @State private var prefetchedNextItems: [DramaItem] = []
    @State private var prefetchedNextHasMore = false
    /// 预拉命中的模块/代次对号：切源/切分类后旧
    /// 预拉不许拼进新源/新分类（只认分类+页码时
    /// 不同源同分类名会串页）
    @State private var prefetchedNextModuleId = ""
    @State private var prefetchedNextGeneration = -1
    @State private var prefetchingGeneration = -1
    /// 网格分页失败就地提示（页脚错误+重试），
    /// 不只记日记让用户对着「加载更多」猜
    @State private var loadMoreErrorText: String?
    @State private var prefetchingNext = false
    /// 在途预拉的分类/页码与任务句柄：滚到尾部时
    /// loadNextPage 等它到货直接消费，不再另发一
    /// 条同页请求与预拉抢 JS 池（旧版预拉睡醒见
    /// loadingMore 直接作废、直拉再等一整轮）
    @State private var prefetchingCategory = ""
    @State private var prefetchingPage = 0
    @State private var prefetchNextTask: Task<Void, Never>?
    /// 首屏填满进行中守卫（防 onAppear/点按重入）；
    /// 代次/分类变了允许新填满接管，旧循环凭令牌
    /// 自行退出，不堵新分类首屏
    @State private var fillingGrid = false
    @State private var fillingToken = 0
    @State private var fillingGeneration = -1
    @State private var fillingCategory = ""
    /// 加载更多令牌：切分类/刷新换批时作废旧请求
    /// 的 loadingMore 占用，旧请求回来凭代次丢弃、
    /// 不许清掉新请求的加载态（旧版旧请求最长堵
    /// 新分类尾格触发 20 秒）
    @State private var loadingMoreToken = 0
    /// 左右滑切类别防连发：一次滑动只切一格
    @State private var lastCategorySwipe = Date.distantPast
    /// 第一页请求代次：连点分类/切源时旧请求后到不
    /// 许覆盖新分类条目（旧版无守门，慢响应回来会把
    /// 已切走的分类内容顶回首页、与选中分类对不上）
    @State private var firstPageGeneration = 0
    @State private var errorText: String?
    /// 站源视图模式（修复轮 17）：默认推荐流，网格为
    /// 原有实现；切换状态不持久化
    @State private var stationMode: StationViewMode = .feed
    /// 导航挂起（修复轮 18）：从推荐流页头推入子页
    /// （搜索）时置位、流暂停；回到首页（根视图重新
    /// 出现）时复位恢复。只传给推荐流，网格不播不受影响
    @State private var navSuspended = false
    /// 站源入口：页头纯图标按钮全屏打开资源页切源（build251 推荐流/网格统一）
    @State private var showResources = false
    /// 改动5：下滑后显示回顶部悬浮钮
    @State private var showBackToTop = false
    /// CatTV 竖屏页头实底态（build253）：Hero 区内
    /// 白字压图+顶部暗角，滚过 Hero 后切实底材质
    /// +主色字，防白字落白底看不见
    @State private var headerSolid = false
    /// 首页根视图是否可见（navSuspended 兜底自愈
    /// 判定用）：推入子页/切标签时 onDisappear 置
    /// 假，回到根视图 onAppear 置真
    @State private var homeRootVisible = false
    /// navSuspended 自愈任务代次：新一轮挂起作废
    /// 上一轮的延迟复查
    @State private var navSuspendGeneration = 0
    /// 冷启动首帧闸（首条无感播放）：推荐流首条撤
    /// 盖前，分类/第一页并行刷新与全量封面预取推
    /// 迟（封面只预取前 6 条），带宽与 JS 池只供
    /// 首条起播；撤盖回调置位后放行。切源重置
    @State private var feedFirstFrameLifted = false
    /// 手动刷新换批代次（抖音 1.0.15）：下拉/重试
    /// 刷新首屏成功换批后自增，推荐流据此整池重置
    /// 到新批官方顺序（同分类合并逻辑只并尾不换批，
    /// 不够表达用户主动刷新）
    @State private var feedRefreshGeneration = 0
    /// 海报横滚进详情 zoom 共享动效命名空间
    /// （官方 matchedTransitionSource/
    /// navigationTransition）
    @Namespace private var heroNamespace
    /// 横版海报当前页（236）：轮播点压图右下，
    /// scrollPosition 跟随横滑更新
    @State private var heroPageId: String?
    /// 切页签隐性重拉守门：TabView 切走再切回会
    /// 重跑 .task，旧版每次都全量刷新分类+第一页
    /// 打源。同源同代次 120 秒内已刷过且有内容
    /// 直接跳过（手动下拉/切源/源更新不受限）
    @MainActor private static var lastReloadAt: [String: Date] = [:]
    /// 封面预取跟滚触发点：每 6 条一个 id→下标，
    /// items 变化时重建，格子 onAppear 只查字典
    @State private var prefetchTriggers: [String: Int] = [:]
    /// 豆瓣热门推荐（build267）：规范化标题→豆瓣
    /// 评分，只排序/显徽章，源内匹配才推、未匹
    /// 配绝不展示；拉不到为空、退化源内评分排序
    @State private var doubanRates: [String: Double] = [:]
    /// 当前条目 id→豆瓣评分（items/豆瓣表变化时
    /// 重算，渲染热路径只查字典不跑标题规范化）
    @State private var matchedRates: [String: Double] = [:]
    @State private var doubanLoading = false
    /// Hero 海报主色（build267）：背景渐变跟随当
    /// 前 Hero 海报，取色失败保持上一色/默认色
    @State private var heroTintColor: Color?
    @State private var heroTintCache: [String: Color] = [:]
    /// 分类条吸顶（build267）：滚过全部分类区后
    /// 顶部改挂液态玻璃透明分类条，大图与历史
    /// 观看随滚动消失、下面只看子网格
    @State private var categoryBarPinned = false
    /// build272 分类大类：用户点过大类/子类时记
    /// 住当前大类上下文（在「全部」里点电影子
    /// 类，子类行仍停在全部不突然收窄）；nil =
    /// 按当前选中分类自动归类（冷启动/左右滑切
    /// 类/切源后）。大类固定六个：全部/电影/
    /// 剧集/综艺/动漫/短剧
    @State private var selectedMajorName: String?

    /// 冷启动种子（推荐流首开不转圈）：init 同步读落
    /// 盘缓存作首帧状态——旧版首帧 items 空、loading
    /// 假，先闪空态/网格骨架，等 .task 跑起来才恢复
    /// 缓存进推荐流。种子命中首帧即推荐流封面秒显，
    /// 后台刷新照常；未命中 loading 初始为真，首帧
    /// 直接全屏骨架（见 body），不闪空态
    @MainActor
    init(
        seedModuleId: String = "",
        seedMode: StationViewMode = .feed,
        seedBlockedIds: Set<String> = []
    ) {
        _stationMode = State(initialValue: seedMode)
        // 豆瓣表种子：6 小时内缓存同步上屏首帧即
        // 按豆瓣序排，过期/无缓存后台拉（失败静默）
        _doubanRates = State(
            initialValue: DoubanRecommend.freshCachedRates()
                ?? [:])
        if !seedModuleId.isEmpty,
           let cached = HomeCatalogCache.load(moduleId: seedModuleId) {
            let cats = cached.categories.filter {
                $0.id != Self.legacyMixedCategoryId
            }
            _categories = State(initialValue: cats)
            _selectedCategory = State(
                initialValue: cats.contains {
                    $0.id == cached.selectedCategory
                } ? cached.selectedCategory : (cats.first?.id ?? "")
            )
            // 冷启动种子同过滤不感兴趣名单（改动11）：
            // 首帧就不顶出已过滤的剧
            _items = State(initialValue: Self.deduped(
                cached.items.filter {
                    !seedBlockedIds.contains($0.id)
                }))
            _itemsModuleId = State(initialValue: seedModuleId)
            _page = State(initialValue: max(1, cached.page))
            _hasMore = State(initialValue: cached.hasMore)
            _loading = State(initialValue: false)
        } else {
            _loading = State(initialValue: true)
        }
    }

    /// 首页冷启动路径的模块调用超时（修复轮 17）：20 秒。
    /// 全局 60 秒守门（ModuleRuntimePool）不动，只缩
    /// 首页的 categories + 第一页 catalogPage 两路——
    /// 冷启动慢模块不再让首页长时间转圈
    private static let homeCallTimeout: TimeInterval = 20

    /// 网格首屏填满目标条数：源一页常只有 6 条
    /// （绿果推荐实测截图），一屏 3 列约 9 格，首
    /// 页上屏尾部触发立刻拉下一页、大胶囊转圈顶
    /// 在首屏正中。第一页到货后串行续拉到 24 条
    /// （约两屏半）再停，首屏一次显示齐全、滚动
    /// 有缓冲；串行单路不扇出打源，最多续 6 页
    /// 防小页源无限拉，失败即停不重试轰炸
    private static let gridFillTarget = 24
    private static let gridFillMaxExtraPages = 6

    /// 老版本宿主合成「推荐」的固定 id：分类交给源，
    /// 宿主不再合成；仅作一次性迁移——老缓存里摘除
    /// 该项、选中落在它上面时迁到源第一个分类
    private static let legacyMixedCategoryId = "__mixed_recommend__"

    var body: some View {
        // 当前 provider 只取一次：currentProvider() 要
        // 扫模块表，旧版 body 里 showsFeed 分支与网格
        // 分支各取一遍、每次重算都付
        let provider = store.currentProvider()
        return homeStack(provider: provider)
            // 紧凑自定义头（修复轮 15，UI-1）：系统大标题栏
            // 约 120pt、内容自屏幕约 21% 处才开始；隐藏
            // 系统标题栏、自绘一行页头，内容起点上移
            // 到安全区下沿。其余
            // 四个 Tab 根页改 .inline 小标题统一口径
            .toolbar(.hidden, for: .navigationBar)
            // 站源页全屏呈现（改动1）：与原「我的-我的资源」同口径；
            // build251 推荐流上方搜索换站源入口，打开时挂起
            // 推荐流、关闭复位（与原推入搜索页同口径）
            .fullScreenCover(isPresented: $showResources) {
                ResourcesView(onDismiss: {
                    showResources = false
                    navSuspended = false
                })
            }
            // 短视频导航透明：底栏不带不透明底，
            // 画面出血到底栏下（短剧/网格恢复系统底）
            .toolbarBackground(
                shortVideoOn ? .hidden : .automatic,
                for: .tabBar)
            .task(id: "\(store.currentSourceId)|\(store.revision(for: store.currentSourceId))") {
                applyStationMode()
                let key = "\(store.currentSourceId)|\(store.revision(for: store.currentSourceId))"
                if !items.isEmpty,
                   itemsModuleId == store.currentSourceId,
                   let last = Self.lastReloadAt[key],
                   Date().timeIntervalSince(last) < 120 {
                    return
                }
                Self.lastReloadAt[key] = Date()
                await reloadFromModule()
            }
            .onChange(of: doubanRates) { _, _ in
                refreshMatchedRates()
            }
            .onChange(of: items) { _, newItems in
                refreshMatchedRates()
                var triggers: [String: Int] = [:]
                for (index, item) in newItems.enumerated()
                where index % 6 == 0 {
                    triggers[item.id] = index
                }
                prefetchTriggers = triggers
            }
            // 资源页改了当前模块的展示设置，首页立即跟随
            .onChange(of: settings.moduleHomeModes) { _, _ in
                applyStationMode()
            }
            // 真随机开关（改动11）：打开即把当前网格
            // 推荐真洗牌一次，不等下次刷新才生效；
            // 关闭后恢复源顺序在下次刷新/切分类时
            .onChange(of: settings.homeTrueRandom) { _, on in
                if on, stationMode == .grid, items.count > 1 {
                    items.shuffle()
                }
            }
            // 不感兴趣名单变化（改动11）：当前条目
            // 立即过滤（长按标记与设置页清空同路；
            // 清空只解除过滤，已移除条目刷新后回来）
            .onChange(of: settings.homeNotInterested) { _, _ in
                items = visibleItems(items)
            }
            // 源设置开关（短视频模式）变更：首页立即
            // 跟随——开则固定推荐流分类，关回原展示
            .onChange(of: settings.moduleSwitchSettings) { _, _ in
                applyStationMode()
                enforceShortVideoCategory()
            }
            // 切源即时收口（修复轮 31）：当前模块一变，
            // 不等 .task 重载，先按新源设置落模式并清掉
            // 旧源条目——旧版只靠 .task(id:) 重跑，从资
            // 源页改当前源切回首页时旧源推荐流会残留顶
            // 上来（2.1.0 真机「切换其他源会自动出现」）
            .onChange(of: store.currentSourceId) { _, newId in
                // 跟随留痕（修复轮 32）：「设为当前」链路
                // 定位用——资源页点按与首页实际跟随各记
                // 一条，日记一对就知道断在哪一段
                DiaryStore.shared.add(
                    "首页跟随：当前模块变为「\(store.currentModule?.name ?? newId)」"
                )
                applyStationMode()
                feedFirstFrameLifted = false
                if itemsModuleId != newId {
                    firstPageGeneration += 1
                    loadingMoreToken += 1
                    loadingMore = false
                    loadMoreErrorText = nil
                    clearPrefetchedNext()
                    items = []
                    // build267 切源清主色/吸顶态，
                    // 不顶旧源海报色与分类条
                    heroTintColor = nil
                    categoryBarPinned = false
                    selectedMajorName = nil
                    itemsModuleId = newId
                    categories = []
                    selectedCategory = ""
                    page = 1
                    hasMore = false
                }
            }
    }

    /// 首页导航栈（拆分 body 表达式：macos-15 旧 Xcode 对
    /// 整条修饰链 type-check 超时，#432 实测；拆成两段各
    /// 自独立推导，行为不变）
    private func homeStack(
        provider: ModuleProvider?
    ) -> some View {
        NavigationStack {
            homeContent(provider: provider)
            .onAppear {
                homeRootVisible = true
                navSuspended = false
                refreshMatchedRates()
                Task { await loadDoubanRates() }
                // 进首页后台 warmup（抖音 1.0.8 预热
                // 身份+推荐首屏缓存）：不阻塞加载，
                // 同模块 5 分钟节流在 store 内收口
                store.warmupCurrentModuleInBackground()
            }
            .onDisappear {
                homeRootVisible = false
            }
            // navSuspended 兜底自愈：置位后延迟复查，
            // 根视图仍可见说明导航没真推入（点按被
            // simultaneous 手势吃掉、链接没触发），
            // 复位防推荐流一直暂停；切回首页标签/
            // 回前台时同样复查一轮
            .onChange(of: navSuspended) { _, suspended in
                if suspended { scheduleNavSuspendSelfHeal() }
            }
            .onChange(of: tabSelection.selected) { _, tab in
                if tab == TabSelectionStore.home, navSuspended {
                    scheduleNavSuspendSelfHeal()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, navSuspended {
                    scheduleNavSuspendSelfHeal()
                }
            }
        }
    }

    /// navSuspended 兜底自愈：延迟复查仍挂起 +
    /// 根视图可见 + 在首页标签 + App 前台才复位；
    /// 真推入子页时根视图已消失（homeRootVisible
    /// 为假），不误恢复子页背后的推荐流出声
    private func scheduleNavSuspendSelfHeal() {
        navSuspendGeneration += 1
        let generation = navSuspendGeneration
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard generation == navSuspendGeneration,
                  navSuspended, homeRootVisible,
                  tabSelection.selected == TabSelectionStore.home,
                  scenePhase == .active else { return }
            navSuspended = false
        }
    }

    /// 推荐流可展示条件：流模式 + 有模块
    /// 且已有条目（缓存秒显或刷新到货）；否则回落到
    /// ScrollView 分支展示加载/空/错误态与网格
    private var showsFeed: Bool {
        stationMode == .feed
            && store.currentModule != nil && !items.isEmpty
            && itemsModuleId == store.currentSourceId
    }

    /// 首页展示方式应用（修复轮 29 补修）：推荐流/网
    /// 格只由「首页推荐设置」里当前源的设置决定
    /// （改动11/12，站源页不再重复摆），页头切换钮
    /// 已撤；切模块时与设置变更时都经这里重应用
    private func applyStationMode() {
        // 源声明只网格（continuousFeed=false，网飞猫）：
        // 无推荐 tab/推荐流，盖过用户展示设置与短视频
        // 开关——内容归源，源不给推荐流宿主不合成
        if store.currentModule?.manifest?.gridOnlyHome == true
            || store.currentModule?.manifest?
                .hasOffHostPlayback == true {
            // 网页播放源（爱优腾）无流可沉浸播，
            // 强制网格，点条目进详情走官方网页，
            // 不进推荐流原生引擎报无地址
            stationMode = .grid
            return
        }
        // 短视频模式开：首页固定推荐流，盖过网格设置
        if shortVideoOn {
            stationMode = .feed
            return
        }
        stationMode = settings.moduleHomeMode(store.currentSourceId)
            == "grid" ? .grid : .feed
    }

    /// 当前源短视频模式是否开（抖音 1.0.13：清单
    /// 声明 + 源设置开关，宿主只呈现）
    private var shortVideoOn: Bool {
        guard let manifest = store.currentModule?.manifest,
              manifest.hasShortVideoMode else { return false }
        return settings.moduleSwitch(
            manifest.id, key: manifest.shortVideoSettingKey,
            default: manifest.shortVideoDefault)
    }

    /// 短视频模式固定分类（manifest homeFeed，如
    /// shortVideo）：源分类表只列短剧分类、不含
    /// homeFeed（抖音 1.0.14 categories 无 shortVideo），
    /// 不能要求分类表含它才钉——旧版因此永不钉，
    /// 短视频模式实际播短剧推荐流，作者/头像/评论
    /// 数/secUid 全空。manifest 声明即钉，catalogPage
    /// 按 homeFeed 拉短视频流
    private var shortVideoCategoryId: String {
        guard shortVideoOn,
              let manifest = store.currentModule?.manifest,
              !manifest.shortVideoHomeFeed.isEmpty
        else { return "" }
        return manifest.shortVideoHomeFeed
    }

    /// 开短视频模式后把选中分类钉到固定推荐流
    private func enforceShortVideoCategory() {
        let fixed = shortVideoCategoryId
        guard !fixed.isEmpty, selectedCategory != fixed
        else { return }
        selectCategory(fixed)
    }

    /// 首页内容四态（build248 自 body 拆出解
    /// 类型检查超时，逻辑不变）
    @ViewBuilder
    private func homeContent(
        provider: ModuleProvider?
    ) -> some View {
            Group {
                // 推荐流真全屏沉浸（修复轮 18）：流独占
                // 整屏（含安全区），页头改悬浮胶囊叠在
                // 画面顶部、不占布局高度；网格模式恢复
                // 页头在流内布局
                if showsFeed, let provider {
                    ZStack(alignment: .top) {
                        StationFeedView(
                            provider: provider,
                            categoryId: selectedCategory,
                            initialItems: items,
                            initialPage: page,
                            initialHasMore: hasMore,
                            navSuspended: navSuspended,
                            shortVideoMode: shortVideoOn,
                            refreshGeneration: feedRefreshGeneration,
                            onPullRefresh: { seenIds in
                                // 下拉换一批开关（改动11）：
                                // 关时下拉不换批，网格同口径
                                guard settings.homePullRefresh
                                else { return }
                                await refreshHomeManually(
                                    seenIds: seenIds
                                )
                            },
                            onFirstFrameLifted: {
                                feedFirstFrameLifted = true
                                // 闸放行后补全量封面预取
                                prefetchCovers()
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        floatingHeader(provider: provider)
                    }
                } else if stationMode == .feed,
                          store.currentModule != nil,
                          items.isEmpty, loading, errorText == nil {
                    // 无缓存冷启动：推荐流全屏骨架（深色
                    // 渐变 + 底部信息胶囊占位），不转圈、
                    // 不闪网格骨架/空态；条目到货即切流
                    ZStack(alignment: .top) {
                        FeedColdSkeleton()
                        floatingHeader(provider: provider)
                    }
                } else if shortVideoOn {
                    // 短视频空/错态也不落网格：不露分类
                    // 胶囊/集数格子，只留骨架+重试
                    ZStack(alignment: .top) {
                        FeedColdSkeleton()
                        floatingHeader(provider: provider)
                        VStack(spacing: 12) {
                            Spacer()
                            Text(errorText ?? "暂无短视频")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.9))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 32)
                            Button("重试") {
                                Haptics.tap()
                                Task { await refreshHomeManually() }
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                            Spacer()
                        }
                    }
                } else {
                    gridHome(provider: provider)
                }
            }
    }

    /// 网格首页（build248 自 body 拆出：body
    /// 表达式过大在旧 Xcode 类型检查超时）。
    /// build253 CatTV：手机竖屏（isWideHome 且
    /// 高>=宽）走沉浸 Hero 布局——滚动区全宽、
    /// Hero 出血到状态栏下、页头悬浮压图（滚过
    /// Hero 切实底）；横屏/大布局保持原流内页头
    /// +横版大卡。方向与安全区每帧读
    /// GeometryReader 实测值，不静态缓存，旋转
    /// 即时重排不跳不挤
    @ViewBuilder
    private func gridHome(
        provider: ModuleProvider?
    ) -> some View {
        // 1.0.7 排序只算一遍往下传: 旧版
        // heroCarousel/currentHeroItem/网格各算
        // 一遍 homeOrdered(过滤+排序+评分解析),
        // body 每重算付三遍, 滚动状态写即卡
        let ordered = homeOrdered
        let currentHero = ordered.hero.first {
            $0.id == heroPageId
        } ?? ordered.hero.first
        return GeometryReader { geo in
            let portrait = geo.size.height >= geo.size.width
            let catTV = isWideHome && portrait
            // Hero 高：屏高约 55%（预览合同 04 顶部
            // 沉浸区占比），保底 380 不挤标题简介、
            // 封顶 560 防大屏手机 Hero 占满首屏
            // 1.0.7 半屏自适应: geo 高不含上下安全
            // 区, 补齐后取半才是真占屏幕一半
            let heroHeight = (geo.size.height
                + geo.safeAreaInsets.top
                + geo.safeAreaInsets.bottom) * 0.5
            // Hero 是否真上屏（开关+条目数+无错误
            // 横幅顶在上方）：决定页头白字压图还是
            // 实底、内容顶部是否给悬浮页头让位
            let catTVHeroShown = catTV
                && settings.homeHeroCarousel
                && items.count >= 2 && errorText == nil
                && !loading
            ScrollViewReader { scrollProxy in
                ZStack(alignment: .bottomTrailing) {
                    VStack(alignment: .leading, spacing: 0) {
                        if !catTV {
                            headerRow(
                                provider: provider,
                                scrollProxy: scrollProxy
                            )
                            .padding(.horizontal, 16)
                            // 改动2：标题行上移贴近状态栏，安全区内留2pt不重叠
                            .padding(.top, 2)
                            .padding(.bottom, 4)
                        }
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                // 回顶部锚点必须在滚动内容内
                                // 首项（旧版挂在滚动区外的
                                // 页头上，scrollTo 滚不动）
                                Color.clear
                                    .frame(
                                        height: catTV
                                            && !catTVHeroShown
                                            ? 110 : 1)
                                    .id("homeTop")
                                stationContent(
                                    provider: provider,
                                    ordered: ordered,
                                    catTV: catTV,
                                    heroHeight: heroHeight,
                                    heroTopInset: geo
                                        .safeAreaInsets.top)
                            }
                            // CatTV 竖屏滚动区全宽，区块
                            // 自带边距、Hero 全出血；其余
                            // 模式统一 16（安全区由系统
                            // 布局先行内缩，横屏左右不压
                            // 刘海/圆角）
                            .padding(
                                .horizontal, catTV ? 0 : 16)
                            .padding(.bottom, 16)
                            // build251 名称先显：骨架→内容不再
                            // 整块淡入，条目一到名称立即上屏，
                            // 骨架只占封面位、封面后到淡入
                        }
                        // 下拉刷新（抖音 1.0.15 换批）：只
                        // 有用户下拉才传 refresh+seen，首
                        // 开/后台刷新不传（见 loadFirstPage）
                        .refreshable {
                            guard settings.homePullRefresh
                            else { return }
                            await refreshHomeManually()
                        }
                        .onScrollPhaseChange { _, phase in
                            // build262 停稳导航栏出现
                            if phase == .idle {
                                tabSelection.setTabBarExpanded(true)
                            }
                        }
                        .onScrollGeometryChange(for: CGFloat.self) {
                            $0.contentOffset.y
                        } action: { oldY, y in
                            // build262 下滑（内容上移/手指
                            // 下滑）导航栏出现；上滑浏览
                            // 才允许收起
                            if y < oldY - 8 {
                                tabSelection.setTabBarExpanded(true)
                            } else if y > oldY + 24, y > 120 {
                                tabSelection.setTabBarExpanded(false)
                            }
                            let show = y > 600
                            if show != showBackToTop {
                                withAnimation(GlassAnim.fade) {
                                    showBackToTop = show
                                }
                            }
                            // 页头实底切换点：滚到 Hero
                            // 底部上方 96pt（页头高约
                            // 72+间距）即切实底，标题不
                            // 落在 Hero 与正文交界的
                            // 半明半暗带上
                            let solid = y > heroHeight - 96
                            if solid != headerSolid {
                                withAnimation(GlassAnim.fade) {
                                    headerSolid = solid
                                }
                            }
                        }
                        // CatTV Hero 出血到状态栏下
                        // （沉浸）；只忽略顶部，左右/
                        // 底部安全区与底栏避让不变
                        .ignoresSafeArea(
                            .container,
                            edges: catTV
                                ? Edge.Set.top : Edge.Set())
                    }
                    .background { homeBackground }
                    .task(id: currentHero?.wideCoverURL
                        ?? "") {
                        await updateHeroTint(
                            item: currentHero)
                    }
                    .overlay(alignment: .top) {
                        if catTV {
                            // build267 下滑吸顶：滚过全
                            // 部分类区后顶部只挂液态玻
                            // 璃透明分类条（源胶囊页头
                            // 让位），回滚到分类区上方
                            // 恢复源胶囊
                            if categoryBarPinned,
                               !categories.isEmpty {
stickyCategoryBar
                            } else {
                                catTVHeader(
                                    provider: provider,
                                    solid: headerSolid
                                        || !catTVHeroShown)
                            }
                        }
                    }
                    // 回到最顶部（老板定版）：与底栏搜索
                    // 圆钮同尺寸（56 视觉圆=命中圆，不再
                    // 48 视觉缩在 56 框里偏轴）、同列右
                    // 对齐（trailing 16 与搜索圆钮右缘
                    // 齐）、间距一致（bottom 12 为与底栏
                    // 顶缘的固定间隔）；顶部隐藏
                    if showBackToTop {
                        Button {
                            Haptics.selection()
                            showBackToTop = false
                            // 真滚回顶部：锚点在滚动内容
                            // 首项，动画滚到 .top
                            withAnimation(
                                .easeInOut(duration: 0.35)
                            ) {
                                scrollProxy.scrollTo(
                                    "homeTop", anchor: .top)
                            }
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(
                                    size: 20, weight: .semibold))
                                .frame(width: 56, height: 56)
                                .glassEffect(
                                    .clear.interactive(),
                                    in: Circle())
                                .shadow(
                                    color: .black.opacity(0.18),
                                    radius: 12, y: 4)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("回到最上方")
                        .padding(.trailing, 16)
                        .padding(.bottom, 12)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                }
            }
        }
    }

    /// CatTV 竖屏悬浮页头（build253，预览合同
    /// 04）：源名大标题+分类名副标题靠左，榜单/
    /// 站源纯图标玻璃圆钮同排靠右（既有定规，
    /// floating 形态）；Hero 区内白字+顶部暗角
    /// 渐变保可读，滚过 Hero 切实底材质+主色字。
    /// 顶部留白读 GeometryReader 安全区实测值，
    /// 随方向/机型实时算不缓存
    private func catTVHeader(
        provider: ModuleProvider?, solid: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: 5) {
            // build267 顶部源胶囊替代源名大字（预
            // 览 01）：黑胶囊白字「源名 · 首页」压
            // Hero 图，分类名由全部分类区/吸顶条
            // 承担不再占页头
            // build270 左上只字：源名纯文字+阴影，
            // 不再黑胶囊底
            Text(currentSourceName)
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                // build272 顶部灰遮挡去掉后靠字
                // 本身双层阴影保可读，不再压暗
                // 整幅海报顶部
                .shadow(
                    color: .black.opacity(0.65),
                    radius: 8, y: 1)
                .shadow(
                    color: .black.opacity(0.45),
                    radius: 2, y: 0)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minHeight: 40)
                .layoutPriority(1)
            Spacer(minLength: 8)
            stationHeaderActions(
                floating: true, provider: provider
            )
            .fixedSize()
        }
        .padding(.horizontal, 16)
        // 页头本体已在安全区内布局（系统随方向
        // 实时内缩，不静态缓存安全区值），顶部
        // 只留 2pt 贴近状态栏；实底/暗角背景另
        // 行出血到状态栏下
        .padding(.top, 2)
        .padding(.bottom, 8)
        .background {
            // build272 老板定：Hero 区内不再铺
            // 顶部灰/黑渐变遮挡大海报，源名靠
            // 双层阴影、圆钮靠自身玻璃保可读；
            // 滚过 Hero 后实底材质不变
        }
        .animation(GlassAnim.fade, value: solid)
    }

    /// 悬浮页头：当前模块名胶囊 + 站源侧按钮（眼睛 /
    /// 榜单 / 站源），各自带玻璃、互不相连。短视频
    /// 模式导航透明：名字与按钮去玻璃底、白字投影
    /// 直接压画面（见 stationHeaderActions 同口径）
    private func floatingHeader(provider: ModuleProvider?) -> some View {
        // 间距 4：右侧圆钮命中框已扩到 44（视觉圆
        // 36 居中），4+4 与旧版视觉间距 8 对齐
        HStack(spacing: 4) {
            if shortVideoOn {
                Text(currentSourceName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(radius: 4)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .frame(height: 36)
            } else {
                // build259 老板定：首页左上角纯文字，
                // 去玻璃胶囊底，只留文字标题（白字+
                // 投影压画面保可读，与短视频模式同
                // 口径）；位置/高度不变，不压状态栏、
                // 与右侧榜单/站源同排
                Text(currentSourceName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45),
                            radius: 4, y: 1)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .frame(height: 36)
            }
            Spacer()
            stationHeaderActions(floating: true, provider: provider)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    /// build259 老板定：首页液态玻璃更透明，页头
    /// 圆钮/回顶/加载更多玻璃 regular→clear。
    /// 页头按钮（封面模糊眼睛 + 榜单 + 站源）：悬浮
    /// 页头与流内页头共用。floating 决定外观——修复
    /// 轮 21 前悬浮时图标直接落整块容器玻璃上，容器
    /// 拆掉后各钮自带玻璃圆底：悬浮用 .clear（它们原
    /// 本就落在 .clear 容器上，透明度保持），36×36；
    /// 流内保持原 .regular 玻璃圆钮 38×38。
    /// build251 老板定：推荐流上方搜索控件换站源入口
    /// 纯图标无文字，网格站源也纯图标统一；搜索只留
    /// 底栏独立圆钮
    private func stationHeaderActions(
        floating: Bool, provider: ModuleProvider?
    ) -> some View {
        // 间距 0：各圆钮命中框 44、视觉圆 36/38
        // 居中，圆间视觉间隙与旧版 spacing 8 对齐
        HStack(spacing: 0) {
            // 封面模糊眼睛按钮（外观设置开启「封面模糊
            // 按钮」才出现）：切换会话模糊模式 全部 ↔ 关闭
            if appearance.blurCoversButton {
                Button {
                    Haptics.selection()
                    blurState.toggle()
                } label: {
                    // 视觉圆 36/38 不变，命中框统一扩到
                    // 44×44（外层 frame + contentShape）
                    if floating, shortVideoOn {
                        Image(systemName: blurState.mode == "off"
                            ? "eye.slash" : "eye")
                            .foregroundStyle(.white)
                            .shadow(radius: 4)
                            .frame(width: 36, height: 36)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    } else if floating {
                        Image(systemName: blurState.mode == "off"
                            ? "eye.slash" : "eye")
                            .frame(width: 36, height: 36)
                            .glassEffect(.clear.interactive(), in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    } else {
                        Image(systemName: blurState.mode == "off"
                            ? "eye.slash" : "eye")
                            .frame(width: 38, height: 38)
                            .glassEffect(.clear.interactive(), in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("封面模糊")
            }
            // 榜单入口（模块全适配）：走数据层双门控
            // rankingBoards（声明 rankings 能力且清单
            // 有榜单才非空），不直读 manifest.rankings
            // 绕过能力门控。hgai 实测也声明三榜，入口
            // 会出现、与 categories 里的榜单分类并存
            // （保留入口，与安卓同口径）。图标圆钮与
            // 搜索同形态，悬浮 .clear / 流内 .regular
            if let provider, !provider.rankingBoards.isEmpty {
                NavigationLink {
                    RankingsView(provider: provider)
                } label: {
                    if floating, shortVideoOn {
                        Image(systemName: "chart.bar.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .shadow(radius: 4)
                            .frame(width: 36, height: 36)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    } else if floating {
                        Image(systemName: "chart.bar.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .glassEffect(.clear.interactive(), in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    } else {
                        // build248 榜单去字：纯图标玻璃圆钮，
                        // 与搜索圆钮同形（无障碍标签保留）
                        Image(systemName: "chart.bar.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 38, height: 38)
                            .glassEffect(
                                .clear.interactive(), in: Circle())
                            .shadow(
                                color: .black.opacity(0.16),
                                radius: 10, y: 3)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("榜单")
                // 推入榜单页同样离开推荐流（与搜索同
                // 口径）：点按置导航挂起，返回复位
                .simultaneousGesture(
                    TapGesture().onEnded { navSuspended = true }
                )
            }
            // 站源入口（build251）：推荐流与网格统一纯
            // 图标无文字（原推荐流是搜索、网格是带字
            // 胶囊），与榜单图标同排同尺寸玻璃实底；
            // 点按全屏打开站源页切源，搜索走底栏圆钮
            Button {
                Haptics.selection()
                // 打开站源页 = 离开推荐流：挂起流播放，
                // 关闭时 fullScreenCover onDismiss 复位
                navSuspended = true
                showResources = true
            } label: {
                if floating, shortVideoOn {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(radius: 4)
                        .frame(width: 36, height: 36)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                } else if floating {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .glassEffect(.clear.interactive(), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                } else {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 38, height: 38)
                        .glassEffect(.clear.interactive(), in: Circle())
                        .shadow(
                            color: .black.opacity(0.16),
                            radius: 10, y: 3)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("站源")
        }
    }

    /// 自定义页头（流内版，网格模式）：源名 + 分类名 +
    /// 页头按钮一行（查看全部/榜单/眼睛靠右，176）。
    /// 悬浮版已由
    /// floatingHeader 独立承载（修复轮 19），不再走
    /// 这里。「首页」标题行删除（修复轮 21，条目 1）：
    /// 与悬浮页头同口径——底部 Tab 已标「首页」，页
    /// 头标题纯占高，删后其余控件整体上移
    private func headerRow(
        provider: ModuleProvider?,
        scrollProxy: ScrollViewProxy
    ) -> some View {
        // 老板定版：榜单（纯图标）/站源与源名标题
        // 同一排靠右，玻璃实底；不再压轮播图、不
        // 单独占行、不下移错开。标题优先保宽，分类
        // 名次之截断，右侧按钮固定尺寸不被挤
        HStack(alignment: .center, spacing: 5) {
            // build267 源胶囊替代源名大字（与竖屏
            // 页头同口径，横屏/大布局底色浅用实
            // 体浅底+主色字）
            Text("\(currentSourceName) · 首页")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(
                    Color.primary.opacity(0.08),
                    in: Capsule())
                .layoutPriority(1)
            if let categoryName = categories.first(where: {
                $0.id == selectedCategory
            })?.name, categoryName != currentSourceName {
                Text(categoryName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            stationHeaderActions(
                floating: false, provider: provider
            )
            .fixedSize()
        }
    }

    /// 网格尾部触发集：最后 12 条 id，滚到即预拉
    /// 下一页（与旧下标判定同提前量）
    private var gridTailIds: Set<String> {
        Set(items.suffix(12).map(\.id))
    }



    /// 豆瓣匹配重算（build267）：只认当前源条目
    /// 标题规范化（去空格标点季数后缀，与共用
    /// 历史同口径 SharedLibrary.normalizeTitle）
    /// 命中豆瓣表；18+ 源不参与豆瓣推荐（隔离
    /// 不破，豆瓣标题绝不注入任何源）
    private func refreshMatchedRates() {
        guard store.currentModule?.manifest?.adult != true,
              !doubanRates.isEmpty else {
            if !matchedRates.isEmpty { matchedRates = [:] }
            return
        }
        var next: [String: Double] = [:]
        for item in items {
            let key = SharedLibrary.normalizeTitle(item.title)
            if let rate = doubanRates[key], rate > 0 {
                next[item.id] = rate
            }
        }
        if next != matchedRates { matchedRates = next }
    }

    /// 拉豆瓣热门（build267）：6 小时缓存命中不
    /// 打网络；失败静默保留现有表（空表时排序
    /// 退化源内 score 降序 Hero），不报错不转圈
    @MainActor
    private func loadDoubanRates() async {
        guard !doubanLoading else { return }
        if store.currentModule?.manifest?.adult == true {
            if !doubanRates.isEmpty { doubanRates = [:] }
            return
        }
        doubanLoading = true
        defer { doubanLoading = false }
        if let rates = await DoubanRecommend.loadRates(),
           rates != doubanRates {
            doubanRates = rates
        }
    }

    /// 源内评分（豆瓣拉不到时 Hero 退化排序用）：
    /// ratingText 里取第一个数字，无数字为 0
    private func sourceScore(_ item: DramaItem) -> Double {
        if let value = Double(item.ratingText) {
            return value
        }
        var number = ""
        var seenDot = false
        for character in item.ratingText {
            if character.isNumber {
                number.append(character)
            } else if character == ".", !seenDot,
                      !number.isEmpty {
                number.append(character)
                seenDot = true
            } else if !number.isEmpty {
                break
            }
        }
        return Double(number) ?? 0
    }

    /// 首页排序（build267 豆瓣推荐）：Hero 豆瓣
    /// 匹配按评分降序优先、不足 10 补原序；子
    /// 网格豆瓣匹配评分降序靠前、其余原序；豆
    /// 瓣无匹配（拉不到/源内没命中）Hero 退化
    /// 源内 score 降序、网格保持原序。只重排当
    /// 前源已有条目，未匹配豆瓣条目绝不展示
    private var homeOrdered: (
        hero: [DramaItem], grid: [DramaItem]
    ) {
        let matched = items.enumerated()
            .filter { matchedRates[$0.element.id] != nil }
            .sorted { left, right in
                let leftRate =
                    matchedRates[left.element.id] ?? 0
                let rightRate =
                    matchedRates[right.element.id] ?? 0
                if leftRate != rightRate {
                    return leftRate > rightRate
                }
                return left.offset < right.offset
            }
            .map(\.element)
        let matchedIds = Set(matched.map(\.id))
        let unmatched = items.filter {
            !matchedIds.contains($0.id)
        }
        guard settings.homeHeroCarousel, items.count >= 2
        else {
            return ([], matched.isEmpty
                ? items : matched + unmatched)
        }
        let hero: [DramaItem]
        if !matched.isEmpty {
            hero = Array((matched + unmatched).prefix(10))
        } else {
            // 1.0.7 评分先算一遍查表: 旧版比较器
            // 内每比一次解析一遍 ratingText,
            // O(n log n) 次字符串扫描
            let scores = items.map(sourceScore)
            hero = Array(items.enumerated()
                .sorted { left, right in
                    let leftScore = scores[left.offset]
                    let rightScore = scores[right.offset]
                    if leftScore != rightScore {
                        return leftScore > rightScore
                    }
                    return left.offset < right.offset
                }
                .map(\.element)
                .prefix(10))
        }
        let heroIds = Set(hero.map(\.id))
        let grid = matched.isEmpty
            ? items.filter { !heroIds.contains($0.id) }
            : matched.filter { !heroIds.contains($0.id) }
                + unmatched.filter {
                    !heroIds.contains($0.id)
                }
        return (hero, grid)
    }

    /// 背景主色渐变（build267）：跟随当前 Hero
    /// 海报主色向下渐隐到系统底色；无主色（取
    /// 色失败/无 Hero）退化中性灰渐变
    private var homeBackground: some View {
        let tint = heroTintColor ?? Color.secondary
        return LinearGradient(
            colors: [
                tint.opacity(
                    colorScheme == .dark ? 0.38 : 0.42),
                tint.opacity(0.14),
                Color(uiColor: .systemBackground),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
        .animation(GlassAnim.fade, value: heroTintColor)
    }

    /// Hero 海报取色（build267）：小图（320 桶，
    /// 多为已缓存封面）缩 8×8 取平均色并按地址
    /// 缓存；失败静默保持上一主色/默认色
    @MainActor
    private func updateHeroTint(
        item: DramaItem?
    ) async {
        guard let item,
              let url = CoverURL.make(item.wideCoverURL)
        else { return }
        let key = url.absoluteString
        if let cached = heroTintCache[key] {
            if heroTintColor != cached {
                withAnimation(GlassAnim.fade) {
                    heroTintColor = cached
                }
            }
            return
        }
        guard let image = await CoverImageCache.shared.load(
            url: url, maxPixelSize: 320,
            priority: .utility),
            let color = PosterTint.averageColor(image)
        else { return }
        heroTintCache[key] = color
        withAnimation(GlassAnim.fade) {
            heroTintColor = color
        }
    }

    /// build272 分类大类固定一排（老板定）：
    /// 全部/电影/剧集/综艺/动漫/短剧，点大类
    /// 下方出该大类子类。源分类表是平的（喜剧
    /// 片/国产剧/…），宿主只按分类名归类呈现，
    /// 不改分类 id、不合成新分类、不打源；归不
    /// 进五大类的（推荐/榜单/纪录/体育/成人
    /// 分类等）只出现在「全部」子类里，不藏
    private static let categoryMajors = [
        "全部", "电影", "剧集", "综艺", "动漫", "短剧",
    ]

    /// 分类名归大类：顺序要紧——短剧先于剧集
    /// （短剧带「剧」）、动漫/综艺先于电影
    /// （动画电影归动漫、综艺电影归综艺按源
    /// 命名习惯靠前者）。只认名字关键词，id
    /// 仅认英文词（数字 type_id 各源口径不一，
    /// 不猜）；归不进返回 nil（进「全部」）
    private func categoryMajor(
        of category: CatalogCategory
    ) -> String? {
        let name = category.name
        let id = category.id.lowercased()
        func has(_ words: [String]) -> Bool {
            words.contains { name.contains($0) }
        }
        if has(["短剧", "微短", "微剧", "竖屏剧"])
            || id.contains("short")
            || id.contains("mini") {
            return "短剧"
        }
        if has(["动漫", "动画", "番剧", "国漫",
                "日漫", "卡通", "国创"])
            || id.contains("anime")
            || id.contains("cartoon") {
            return "动漫"
        }
        if has(["综艺", "真人秀", "脱口秀",
                "晚会", "选秀", "演唱会"])
            || id.contains("variety")
            || id.contains("show") {
            return "综艺"
        }
        if has(["电影", "影片", "院线", "纪录"])
            || name.hasSuffix("片")
            || id.contains("movie")
            || id.contains("film") {
            return "电影"
        }
        if has(["电视剧", "剧集", "连续剧",
                "网络剧", "网剧"])
            || name.hasSuffix("剧")
            || id.contains("series")
            || id.contains("drama")
            || id == "tv" {
            return "剧集"
        }
        return nil
    }

    /// 某大类的子类：全部 = 源全部分类原序；
    /// 其余 = 归入该大类的分类原序
    private func subcategories(
        of major: String
    ) -> [CatalogCategory] {
        if major == "全部" { return categories }
        return categories.filter {
            categoryMajor(of: $0) == major
        }
    }

    /// 当前生效大类：用户点过的大类优先（该
    /// 大类仍有子类才认，全部恒认）；没点过按
    /// 当前选中分类归类，归不进落「全部」
    private var effectiveMajor: String {
        if let picked = selectedMajorName,
           picked == "全部"
            || !subcategories(of: picked).isEmpty {
            return picked
        }
        guard let current = categories.first(
            where: { $0.id == selectedCategory }),
              let major = categoryMajor(of: current)
        else { return "全部" }
        return major
    }

    /// 点大类：记大类上下文 + 切到该大类代表
    /// 分类（同名分类优先，如「电影」本身；
    /// 全部优先同名/推荐类；没有同名切第一个
    /// 子类），子类行随即只显该大类子类。空
    /// 大类按钮已禁用，走不到这里
    private func selectMajor(_ major: String) {
        let subs = subcategories(of: major)
        guard !subs.isEmpty else { return }
        selectedMajorName = major
        // 代表分类优先级：同名 > 全部X/X全部
        // > 电视剧（剧集）> 推荐类（全部）
        let representative = subs.first {
            $0.name == major
        } ?? subs.first {
            $0.name == "全部" + major
                || $0.name == major + "全部"
                || (major == "剧集"
                    && $0.name == "电视剧")
        } ?? subs.first {
            major == "全部"
                && ["推荐", "首页", "热门推荐",
                    "精选"].contains($0.name)
        } ?? subs.first
        if let representative {
            selectCategory(representative.id)
        }
    }

    /// 分类胶囊条（build272 大类+子类两排）：
    /// 流内一条、下滑碰顶挂最上面悬浮（吸顶
    /// 触发见 catTVCategorySection），两处共用
    /// 同一组件。玻璃加深（regular + 黑色调，
    /// 旧版 clear 透明压海报黑字看不清，271
    /// 真机实证）、字加粗加阴影、选中白底黑
    /// 字。两排各自定高、整条定高 86——横滚
    /// ScrollView 不定高会把悬浮层撑满整屏、
    /// 玻璃跟着撑成大块压海报挡触摸（270 真
    /// 机实证），定高后只有这一条吃触摸，条
    /// 外网格照常滑动点按（挂顶不挡触摸保持）
    private var stickyCategoryBar: some View {
        categoryCapsuleBar(horizontalPadding: 12)
    }

    /// 1.0.7 短剧分类模式(老板定): 分类栏跟
    /// 类型走——短剧源/短剧类型显示短剧分类,
    /// 不摆电影/剧集/综艺/动漫那套大类。判定
    /// 不硬编码源 id: ①源分类全归不进非短剧
    /// 大类且(有短剧类/条目过半源标短剧/分类
    /// 全是题材名归不进大类)=纯短剧源, 显源
    /// 自身全部分类; ②混合源当前在大类「短
    /// 剧」里, 显短剧子类+一个「全部」回退胶
    /// 囊(不回退就困在短剧里出不去)。返回 nil
    /// 走原大类一排
    private var shortDramaCategoryBar:
        (categories: [CatalogCategory],
         showsBack: Bool)? {
        guard !categories.isEmpty else { return nil }
        let majors = categories.map {
            categoryMajor(of: $0)
        }
        let hasOtherMajor = majors.contains {
            $0 != nil && $0 != "短剧"
        }
        if !hasOtherMajor {
            let hasShort = majors.contains("短剧")
            let allUnclassified = majors.allSatisfy {
                $0 == nil
            }
            if hasShort || allUnclassified
                || shortDramaGrid {
                return (categories, false)
            }
            return nil
        }
        if effectiveMajor == "短剧" {
            let subs = subcategories(of: "短剧")
            if !subs.isEmpty {
                return (subs, true)
            }
        }
        return nil
    }

    private func categoryCapsuleBar(
        horizontalPadding: CGFloat
    ) -> some View {
        // 1.0.7 大类有无一遍算清: 旧版每颗胶囊
        // 各 filter 一遍全分类表判空, 两条分类
        // 栏(流内+吸顶)每帧 body 付 12 遍扫描
        let presentMajors = Set(
            categories.compactMap {
                categoryMajor(of: $0)
            })
        let major = effectiveMajor
        let shortBar = shortDramaCategoryBar
        return VStack(spacing: 2) {
            if let shortBar {
                // 短剧分类横滚一排: 源给什么分类
                // 显什么(推荐/都市/言情/逆袭…),
                // 选中白底黑字与大类同口径; 定高
                // 38 与大类排同高, 整条不跳版
                ScrollView(
                    .horizontal, showsIndicators: false
                ) {
                    HStack(spacing: 4) {
                        if shortBar.showsBack {
                            categoryCapsule(
                                title: "全部",
                                selected: false
                            ) {
                                selectMajor("全部")
                            }
                        }
                        ForEach(shortBar.categories) {
                            category in
                            categoryCapsule(
                                title: category.name,
                                selected: category.id
                                    == selectedCategory
                            ) {
                                selectedMajorName =
                                    shortBar.showsBack
                                    ? "短剧" : nil
                                selectCategory(
                                    category.id)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .frame(height: 38)
            } else {
                // 大类一排：六个等宽，不横滚
                HStack(spacing: 4) {
                    ForEach(
                        Self.categoryMajors, id: \.self
                    ) { name in
                        let empty = name != "全部"
                            && !presentMajors
                                .contains(name)
                        Button {
                            selectMajor(name)
                        } label: {
                            Text(name)
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(
                                    major == name
                                        ? Color.black
                                        : Color.white.opacity(
                                            empty ? 0.38 : 0.95))
                                .shadow(
                                    color: major == name
                                        ? .clear
                                        : .black.opacity(0.55),
                                    radius: 3, y: 1)
                                .lineLimit(1)
                                .frame(
                                    maxWidth: .infinity,
                                    minHeight: 30)
                                .background(
                                    major == name
                                        ? Color.white
                                        : Color.white
                                            .opacity(0.14),
                                    in: Capsule())
                                .frame(minHeight: 38)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(empty)
                        .accessibilityLabel(
                            empty
                                ? "\(name)（暂无分类）" : name)
                    }
                }
                .padding(.horizontal, 6)
                .frame(height: 38)
            }
        }
        .padding(.vertical, 3)
        .frame(height: 46)
        // 玻璃加深：regular 实体玻璃 + 黑色调，
        // 压任何海报都看得清白字；描边给胶囊
        // 轮廓，阴影与海报分层
        .glassEffect(
            .regular.tint(.black.opacity(0.55)),
            in: RoundedRectangle(cornerRadius: 24))
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(
                    Color.white.opacity(0.28),
                    lineWidth: 1))
        .shadow(
            color: .black.opacity(0.22), radius: 10, y: 4)
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 2)
    }

    /// 短剧分类胶囊: 与大类胶囊同字重/同选中
    /// 态, 宽随字走(题材名长短不一不截断)
    private func categoryCapsule(
        title: String, selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.bold))
                .foregroundStyle(
                    selected
                        ? Color.black
                        : Color.white.opacity(0.95))
                .shadow(
                    color: selected
                        ? .clear
                        : .black.opacity(0.55),
                    radius: 3, y: 1)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: 30)
                .background(
                    selected
                        ? Color.white
                        : Color.white.opacity(0.14),
                    in: Capsule())
                .frame(minHeight: 38)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    /// 海报横滚（236 横版改版，与安卓 459 统一）：
    /// 手机全宽 16:9 大海报整页横滑、轮播点压图
    /// 右下；pad/电视大布局保持 177 的横滚小卡
    /// （一屏两张多露边）。取当前分类前 10 条，
    /// 源胶囊、年份/类型/时长/评分胶囊、简介压图，
    /// 点海报进详情走官方 zoom 共享动效；网格
    /// 内容与功能原样保留在下方
    @ViewBuilder
    private func heroCarousel(
        provider: ModuleProvider,
        heroItems: [DramaItem],
        catTV: Bool = false,
        catTVHeight: CGFloat = 0
    ) -> some View {
        // 轮播大卡开关（改动11，默认开）：关时整块
        // 不出，网格改从第一条全量展示（见网格 ForEach）
        if heroItems.count >= 2 {
            Group {
                if catTV {
                    // CatTV 沉浸 Hero（build253）：全宽
                    // 出血、屏高约 55%，封面放大裁切+
                    // 暗角，标题/评分/简介左下（只显
                    // 源实际返回字段，不假造横图/logo/
                    // 多评分，TMDB 二期再说）
                    heroScroll(
                        provider: provider,
                        heroItems: heroItems, catTV: true)
                        .frame(height: catTVHeight)
                } else if isWideHome {
                    heroScroll(provider: provider, heroItems: heroItems)
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                } else {
                    heroScroll(provider: provider, heroItems: heroItems)
                        .frame(height: heroHeight)
                }
            }
            // 榜单/站源在页头右侧（CatTV 竖屏悬浮
            // 页头同排靠右），不压轮播图本体
        }
    }

    private func heroScroll(
        provider: ModuleProvider, heroItems: [DramaItem],
        catTV: Bool = false
    ) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomTrailing) {
                ScrollView(
                    .horizontal, showsIndicators: false
                ) {
                    LazyHStack(spacing: isWideHome ? 0 : 12) {
                        ForEach(heroItems) { item in
                            heroCard(
                                provider: provider, item: item,
                                width: heroCardWidth(geo.size.width),
                                height: heroCardHeight(geo.size),
                                catTV: catTV
                            )
                            .id(item.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $heroPageId)
                // 自动轮播（改动11，默认关）：开时每
                // 4 秒进下一张、末张回首张；手动横滑
                // 改 heroPageId 即重启计时，不抢手势；
                // 减弱动态效果/首页不可见时不自动走
                .task(id: heroAutoplayKey(heroItems: heroItems)) {
                    guard settings.homeHeroAutoplay,
                          settings.homeHeroCarousel,
                          !reduceMotion, homeRootVisible,
                          heroItems.count >= 2 else { return }
                    try? await Task.sleep(
                        nanoseconds: 4_000_000_000)
                    guard !Task.isCancelled,
                          settings.homeHeroAutoplay,
                          homeRootVisible else { return }
                    let current = heroItems.firstIndex {
                        $0.id == heroPageId
                    } ?? 0
                    let next = heroItems[
                        (current + 1) % heroItems.count]
                    withAnimation(GlassAnim.select) {
                        heroPageId = next.id
                    }
                }
                if isWideHome {
                    heroDots(heroItems: heroItems)
                }
            }
        }
    }

    /// 海报卡宽：手机全宽整页；大布局封顶 260、
    /// 小屏保底 148，一屏两张整 + 下一张露边
    private func heroCardWidth(_ available: CGFloat) -> CGFloat {
        if isWideHome { return available }
        return min(260, max(148, (available - 12) / 2.18))
    }

    private func heroCardHeight(_ size: CGSize) -> CGFloat {
        isWideHome ? size.height : heroHeight
    }

    private var heroCornerRadius: CGFloat {
        isWideHome ? 12 : 18
    }

    /// 自动轮播任务键：开关/当前页/可见性任一
    /// 变化都重启 4 秒计时（手动滑走即顺延）
    private func heroAutoplayKey(
        heroItems: [DramaItem]
    ) -> String {
        "\(settings.homeHeroAutoplay)|\(heroPageId ?? "")"
            + "|\(homeRootVisible)|\(heroItems.count)"
            + "|\(heroItems.first?.id ?? "")"
    }

    /// 长按「不感兴趣」（改动11）：记入本机名单
    /// （按源隔离持久化）并立即从当前首页移除，
    /// 后续各加载路径经 visibleItems 统一过滤
    private func markNotInterested(_ item: DramaItem) {
        settings.markNotInterested(
            moduleId: store.currentSourceId, itemId: item.id)
        items.removeAll { $0.id == item.id }
        if heroPageId == item.id { heroPageId = nil }
        Haptics.selection()
        DiaryStore.shared.add(
            "首页不感兴趣：已过滤《\(item.title)》"
                + "（\(store.currentSourceId)）")
    }

    /// 轮播点（236 参考图）：压图右下，当前页
    /// 拉长白点、其余半透明白点，不再占图下行
    private func heroDots(heroItems: [DramaItem]) -> some View {
        let current = heroItems.firstIndex {
            $0.id == heroPageId
        } ?? 0
        return HStack(spacing: 5) {
            ForEach(heroItems.indices, id: \.self) { index in
                Capsule()
                    .fill(Color.white.opacity(
                        index == current ? 1 : 0.45))
                    .frame(
                        width: index == current ? 14 : 6,
                        height: 6)
            }
        }
        .padding(12)
        .allowsHitTesting(false)
        // 轮播点拉长/缩回走选中 spring，不再硬切
        // （与安卓指示胶囊同口径，滑动落定触发）
        .animation(GlassAnim.select, value: heroPageId)
    }

    private func heroCard(
        provider: ModuleProvider, item: DramaItem,
        width: CGFloat, height: CGFloat,
        catTV: Bool = false
    ) -> some View {
        // CatTV 全出血无圆角；其余保持原圆角
        let radius: CGFloat = catTV ? 0 : heroCornerRadius
        return NavigationLink {
            DramaDetailView(
                provider: provider,
                item: item,
                zoomNamespace: heroNamespace,
                zoomSourceID: "hero-" + item.id
            )
        } label: {
            ZStack(alignment: .bottomLeading) {
                // build272 大海报完整显示（老板
                // 定）：前景整张图 .fit 等比放进
                // 卡框，竖版海报/横版图都不裁任
                // 何一边（旧版 .fill 填满 55% 屏
                // 高框，竖版上下、横版左右都被
                // 裁掉）；框内余白用同图小档模糊
                // 衬底，不留灰/白空块。取图口径
                // 不变：横版图优先、没给回落竖版
                // 封面，全宽 Hero 1080 档、大布局
                // 小卡 540，模糊衬底 320 档
                // 1.0.7 大海报半屏铺满(老板定):
                // 前景 .fill 等比放大裁切填满整框,
                // 竖版短剧海报不再居中留两侧灰黑边;
                // 模糊衬底一并去掉——铺满后无余白
                // 可衬, 每卡一张 blur28 全卡模糊在
                // 横滑/纵滚时逐帧重算也是卡顿源
                ZStack {
                    Color.black
                    CoverImageView(
                        url: CoverURL.make(
                            item.wideCoverURL),
                        maxPixelSize: catTV || isWideHome
                            ? 1080 : 540,
                        contentMode: .fill)
                        .frame(
                            width: width, height: height)
                        .clipped()
                }
                .frame(width: width, height: height)
                .clipped()
                .coverBlur(
                    source: provider.manifest.id,
                    explore: true
                )
                // build272 顶部灰遮挡去掉：渐变
                // 只在底部托标题简介，上半幅全透
                // 明，海报顶部完整露出；源名/圆钮
                // 靠阴影与自身玻璃保可读
                LinearGradient(
                    colors: [
                        .clear,
                        .clear,
                        Color.black.opacity(0.55),
                        Color.black.opacity(0.85),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
                heroText(item: item, catTV: catTV)
            }
            .frame(width: width, height: height)
            .clipShape(
                RoundedRectangle(cornerRadius: radius))
            .matchedTransitionSource(
                id: "hero-" + item.id,
                in: heroNamespace
            )
            .contentShape(
                RoundedRectangle(cornerRadius: radius))
        }
        .buttonStyle(CardPressButtonStyle())
        .simultaneousGesture(
            TapGesture().onEnded {
                Haptics.tap()
            })
        .contextMenu {
            Button(role: .destructive) {
                markNotInterested(item)
            } label: {
                Label("不感兴趣", systemImage: "eye.slash")
            }
        }
    }

    /// 海报压图文字：手机横版标题 20 粗、简介
    /// 15 单行（与安卓 459 同口径），右侧给轮播
    /// 点留位；大布局保持原 headline/caption2
    @ViewBuilder
    private func heroText(
        item: DramaItem, catTV: Bool = false
    ) -> some View {
        if catTV {
            catTVHeroText(item: item)
        } else {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.title)
                .font(isWideHome
                    ? .system(size: 20, weight: .bold)
                    : .headline.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(isWideHome ? 1 : 2)
            DramaMetaChips(
                item: item,
                sourceName: currentSourceName,
                onDark: true
            )
            // build267 豆瓣徽章：源内匹配到豆瓣评
            // 分才显，没匹配不编不占位
            if let rate = matchedRates[item.id] {
                Text("豆瓣 \(String(format: "%.1f", rate))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(
                        Color.green.opacity(0.85),
                        in: Capsule())
            }
            if !item.desc.isEmpty {
                Text(item.desc)
                    .font(isWideHome
                        ? .system(size: 15) : .caption2)
                    .foregroundStyle(
                        .white.opacity(isWideHome ? 0.92 : 0.88))
                    .lineLimit(1)
            }
        }
        .padding(12)
        .padding(.trailing, isWideHome ? 64 : 0)
        }
    }

    /// CatTV Hero 左下文字（build253，预览合同
    /// 04）：大标题、年份·集数·类型一行、评分
    /// 胶囊（源给 ratingText 才显，单评分不冒充
    /// TMDB/豆瓣多评分）、简介两行；字段全空的
    /// 行整行不出，不假造
    private func catTVHeroText(item: DramaItem) -> some View {
        let meta = [
            item.year,
            item.totalEpisodes > 0
                ? "共\(item.totalEpisodes)集" : "",
            item.typeName,
        ].filter { !$0.isEmpty }
            .joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 8) {
            Text(item.title)
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .shadow(
                    color: .black.opacity(0.4),
                    radius: 8, y: 2)
            if !meta.isEmpty {
                Text(meta)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
            }
            // 评分徽章有才显不编：源评分与豆瓣评
            // 分（build267 源内匹配才有）并排，
            // 两者皆无整行不出
            if !item.ratingText.isEmpty
                || matchedRates[item.id] != nil {
                HStack(spacing: 6) {
                    if !item.ratingText.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "star.fill")
                            Text(item.ratingText)
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 28)
                        .background(
                            Color.black.opacity(0.42),
                            in: Capsule())
                    }
                    if let rate = matchedRates[item.id] {
                        Text("豆瓣 "
                            + String(
                                format: "%.1f", rate))
                            .padding(.horizontal, 10)
                            .frame(minHeight: 28)
                            .background(
                                Color.green.opacity(0.85),
                                in: Capsule())
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            }
            if !item.desc.isEmpty {
                Text(item.desc)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        // 底部留 34 给轮播点行，文字不压点
        .padding(.bottom, 34)
    }

    /// CatTV 历史观看横卡（build253，预览合同
    /// 04）：有真播放记录才出整区；横卡 16:9
    /// 封面+进度条（时长/位置都有才显进度）、
    /// 标题、继续看·第N集；点按进详情续播。
    /// 只取最近 30 条过滤源可用后取 10，不全表
    /// 扫 provider 拖渲染
    @ViewBuilder
    private func catTVHistorySection() -> some View {
        // build262 首页网格与历史/收藏同口径：勾选
        // 源合并显示、未勾选异源严格隔离不串源
        let entries = Array(
            SharedLibrary.mergeForDisplay(
                historyStore.entries,
                currentSource: store.currentSourceId,
                shared: Set(settings.sharedHistorySources)
            ).filter {
                $0.hasPlaybackRecord
                    && !$0.title.isEmpty
                    && store.provider(for: $0.source) != nil
            }.prefix(10))
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("历史观看")
                    .font(.system(size: 20, weight: .bold))
                    .padding(.horizontal, 16)
                ScrollView(
                    .horizontal, showsIndicators: false
                ) {
                    LazyHStack(
                        alignment: .top, spacing: 12
                    ) {
                        ForEach(entries) { entry in
                            if let provider = store.provider(
                                for: entry.source
                            ) {
                                NavigationLink {
                                    DramaDetailView(
                                        provider: provider,
                                        item: entry.dramaItem)
                                } label: {
                                    catTVHistoryCard(entry)
                                }
                                .buttonStyle(
                                    CardPressButtonStyle())
                                .simultaneousGesture(
                                    TapGesture().onEnded {
                                        Haptics.tap()
                                    })
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .onAppear {
                // 横卡封面预取（磁盘缓存秒显口径
                // 与网格一致，384 桶）
                CoverImageCache.prefetch(
                    urls: entries.compactMap {
                        CoverURL.make($0.coverURL)
                    },
                    // 横卡 172pt@3x≈516px，540 档
                    maxPixelSize: 540)
            }
        }
    }

    private func catTVHistoryCard(
        _ entry: StationHistoryEntry
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverFrame(
                coverURL: entry.coverURL,
                cornerRadius: 12,
                maxPixelSize: 540,
                aspectRatio: 16.0 / 9.0)
                .coverBlur(
                    source: entry.source, explore: true)
                .overlay(alignment: .bottom) {
                    // 进度条只认真实位置/时长，
                    // 缺任一不画假进度
                    if entry.duration > 1,
                       entry.position > 0 {
                        GeometryReader { bar in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(.white.opacity(0.35))
                                Capsule()
                                    .fill(.white)
                                    .frame(
                                        width: bar.size.width
                                            * CGFloat(min(
                                                entry.position
                                                    / entry.duration,
                                                1)))
                            }
                        }
                        .frame(height: 3)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    // build267 百分比压图右下（预览
                    // 01）：与进度条同认真实位置/
                    // 时长，缺任一不显假百分比
                    if entry.duration > 1,
                       entry.position > 0 {
                        Text("\(Int(min(entry.position / entry.duration, 1) * 100))%")
                            .font(.system(
                                size: 13,
                                weight: .semibold))
                            .foregroundStyle(.white)
                            .shadow(
                                color: .black.opacity(0.45),
                                radius: 4, y: 1)
                            .padding(.trailing, 8)
                            .padding(.bottom, 14)
                            .allowsHitTesting(false)
                    }
                }
            Text(entry.title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(entry.finished
                ? "已看完"
                : "继续看 · 第\(entry.episodeNumber)集")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 172, alignment: .leading)
    }

    /// 分类栏（build270，老板定）：分类大图/拼图
    /// 不要了，只留悬浮玻璃胶囊小条。流内一条，
    /// 下滑碰顶（条顶到页头下）触发挂最上面悬浮，
    /// 回滚自动撤下；悬浮条只有胶囊条本身吃触摸，
    /// 条外区域不挡下面网格滑动点按
    @ViewBuilder
    private func catTVCategorySection() -> some View {
        if !categories.isEmpty {
            stickyCategoryBar
                .opacity(categoryBarPinned ? 0 : 1)
                // 挂顶后流内这条隐形，不许再吃触摸
                .allowsHitTesting(!categoryBarPinned)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .global).minY
                } action: { _, minY in
                    // 碰顶触发：条顶滚到页头下方即挂
                    // 最上面；回滚上来自动撤下
                    let pinned = minY <= 58
                    if pinned != categoryBarPinned {
                        withAnimation(GlassAnim.fade) {
                            categoryBarPinned = pinned
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private func stationContent(
        provider: ModuleProvider?,
        ordered: (hero: [DramaItem], grid: [DramaItem]),
        catTV: Bool = false,
        heroHeight: CGFloat = 0,
        heroTopInset: CGFloat = 0
    ) -> some View {
        if store.currentModule == nil {
            // 空状态统一到 ContentUnavailableView（修复轮 15，UI-2）
            ContentUnavailableView(
                "还没有可用的站源模块",
                systemImage: "puzzlepiece.extension",
                description: Text(store.providerError() ?? "去「资源」页从 URL 安装一个模块，或先装内置示例模块验证链路。")
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .padding(.horizontal, sectionPad(catTV))
        } else {
            // CatTV 竖屏分类在 Hero 下（见
            // catTVCategorySection，下滑挂顶）；
            // 横屏/大布局分类条在顶部流内。两处
            // 同一 build272 大类+子类胶囊条，
            // 横屏外层已有 16 边距，胶囊不再叠加
            if !catTV, !categories.isEmpty {
                categoryCapsuleBar(horizontalPadding: 0)
            }

            if let errorText {
                VStack(alignment: .leading, spacing: 8) {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Button("重试") {
                        Haptics.tap()
                        Task { await refreshHomeManually() }
                    }
                    .font(.footnote)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .glassEffect(.clear.tint(.red.opacity(0.03)), in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, sectionPad(catTV))
            }

            if loading && items.isEmpty {
                // 骨架占位（修复轮 17）：无缓存冷启动时
                // 显示格子骨架，不再整屏只有一个转圈
                // CatTV 竖屏骨架与竖卡网格同形
                // （2:3 自适应列），骨架→竖卡不跳版；
                // 其余保持横版骨架
                HomeSkeletonGrid(
                        // 强制竖卡（网飞猫）骨架同竖卡
                        // 列宽 104/128，不用横卡列宽
                        minimumWidth: catTV
                            || forceVerticalGrid
                            || shortDramaGrid
                            ? (dynamicTypeSize
                                >= .accessibility1
                                ? (settings
                                    .homeWideCardColumns >= 3
                                    ? 104 : 128)
                                : (settings
                                    .homeWideCardColumns >= 3
                                    ? 80 : 104))
                            : gridMinimumWidth,
                        wide: !catTV && !forceVerticalGrid
                            && !shortDramaGrid,
                        // 手机固定列数与真实网格同设置；
                        // 大布局/CatTV 传 0 走自适应列宽
                        wideColumns: isWideHome && !catTV
                            && !forceVerticalGrid
                            && !shortDramaGrid
                            ? settings.homeWideCardColumns : 0)
                    .padding(.horizontal, sectionPad(catTV))
                    .transition(.opacity)
            } else if items.isEmpty && errorText == nil && !loading {
                ContentUnavailableView(
                    "这个分类暂时没有内容",
                    systemImage: "film.stack",
                    description: Text("换个分类看看。")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .padding(.horizontal, sectionPad(catTV))
                .transition(.opacity)
            } else if let provider {
                // CatTV 顺序（预览合同 04）：沉浸
                // Hero → 历史观看横卡 → 全部分类 →
                // 推荐竖卡网格；横屏/大布局原顺序
                heroCarousel(
                    provider: provider,
                    heroItems: ordered.hero, catTV: catTV,
                    // build271 大图顶满：Hero 高补上
                    // 顶部安全区，再负边距同量上移，
                    // 图贴屏顶、底边位置不变；旧版只
                    // 抵消 17，安全区那截留成灰块
                    catTVHeight: heroHeight
                        + (catTV ? heroTopInset : 0))
                    .padding(
                        .top,
                        catTV
                            && settings.homeHeroCarousel
                            && items.count >= 2
                            && errorText == nil
                            ? -(17 + heroTopInset) : 0)
                if catTV {
                    catTVHistorySection()
                    catTVCategorySection()
                }
                if isWideHome {
                    // 内容块标题（236 参考图）：横版海报
                    // 下大标题，与安卓 459「推荐」20 粗同口径
                    Text("推荐")
                        .font(.system(size: 20, weight: .bold))
                        .frame(
                            maxWidth: .infinity,
                            alignment: .leading)
                        .padding(.top, 2)
                        .padding(
                            .horizontal, sectionPad(catTV))
                }
                // 网格不再重复海报横滚的前 10 条：
                // 旧版同 10 条出现两遍挤首屏、封面
                // 双份加载。海报不足 2 条或轮播大卡
                // 关闭（改动11）时网格全量
                LazyVGrid(
                    columns: recommendColumns(
                        catTV: catTV || forceVerticalGrid
                            || shortDramaGrid),
                    spacing: homeGridRowSpacing
                ) {
                    // 不带下标枚举：旧版每帧 Array(enumerated())
                    // 全表拷贝 + 每格 onAppear 写 lastVisibleIndex
                    // 状态触发整页重算，滚动越深越卡。分页判定
                    // 改认尾部 12 条 id 集合，非尾格出现零状态写
                    // build267 子网格豆瓣序（见
                    // homeOrdered）：豆瓣匹配靠前、
                    // 其余原序，Hero 已占条目不重复
                    ForEach(ordered.grid) { item in
                        NavigationLink {
                            DramaDetailView(
                                provider: provider, item: item,
                                zoomNamespace: heroNamespace,
                                zoomSourceID: "grid-" + item.id
                            )
                        } label: {
                            DramaCell(
                                item: item,
                                doubanRate:
                                    matchedRates[item.id],
                                moduleId: provider.manifest.id,
                                blurMode: blurState.mode,
                                blurButton: appearance.blurCoversButton,
                                blurAll: appearance.blurAllCovers,
                                // 改动4：网格封面384降采样秒显（原540解码慢）；
                                // 大布局横卡更宽，升 540 保清晰
                                coverPixelSize: gridCoverPixelSize,
                                // CatTV 竖屏推荐竖卡 2:3
                                // （名称先显、骨架只占封面
                                // 位、预取 36 张同桶不变）；
                                // 横屏/大布局 16:9 横版大卡；
                                // 网飞猫强制竖卡全方向 2:3
                                wide: !catTV
                                    && !forceVerticalGrid
                                    && !shortDramaGrid
                            )
                            .equatable()
                            .matchedTransitionSource(
                                id: "grid-" + item.id,
                                in: heroNamespace
                            )
                        }
                        .buttonStyle(CardPressButtonStyle())
                        .simultaneousGesture(
                            TapGesture().onEnded { Haptics.tap() })
                        .contextMenu {
                            Button(role: .destructive) {
                                markNotInterested(item)
                            } label: {
                                Label(
                                    "不感兴趣",
                                    systemImage: "eye.slash")
                            }
                        }
                        // 分页提前量（修复轮 15，F4）：滚到
                        // 距尾部约两行时就预拉下一页，不等
                        // 滚到底再点「加载更多」
                        .onAppear {
                            // 预取跟滚：滚到每 12 条触发
                            // 点即预取其后窗口封面，不再
                            // 只靠翻页时预取、快滑白格
                            if let index = prefetchTriggers[item.id],
                               index > lastVisibleIndex {
                                lastVisibleIndex = index
                                prefetchCovers(from: index)
                            }
                            if gridTailIds.contains(item.id) {
                                let tailStart = max(
                                    0, items.count - 12
                                )
                                if tailStart > lastVisibleIndex {
                                    lastVisibleIndex = tailStart
                                }
                                // 第一页刷新在途不抢拉下
                                // 一页（拉了也会被第一页
                                // 落地重置、白等一轮）；
                                // 刷新落地自带首屏填满
                                if hasMore, !loadingMore,
                                   !loading {
                                    Task { await loadMoreGrid() }
                                }
                            }
                        }
                    }
                }
                // 左右滑切换类别（只网格区，避开分类胶囊
                // 横滚）：横向占优且位移够大才切，纵向
                // 滚动不受影响
                .simultaneousGesture(
                    DragGesture(minimumDistance: 40)
                        .onEnded { value in
                            handleCategorySwipe(value.translation)
                        }
                )
                .id("homeGrid")
                .padding(.horizontal, sectionPad(catTV))
                if hasMore {
                    if loadingMore {
                        // 加载中只显一排骨架格续上网格，
                        // 不再大胶囊转圈顶在首屏（用户
                        // 原话：不能第一时间显示齐全、
                        // 老是转圈）
                        LazyVGrid(
                            columns: recommendColumns(
                                catTV: catTV
                                    || forceVerticalGrid
                                    || shortDramaGrid),
                            spacing: homeGridRowSpacing
                        ) {
                            ForEach(
                                0..<4,
                                id: \.self
                            ) { _ in
                                HomeSkeletonCell(
                                    wide: !catTV
                                        && !forceVerticalGrid
                                        && !shortDramaGrid)
                            }
                        }
                        .padding(
                            .horizontal, sectionPad(catTV))
                        .opacity(0.6)
                    } else if let loadMoreErrorText {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(loadMoreErrorText)
                                .font(.footnote)
                                .foregroundStyle(.red)
                            Button("重试") {
                                Haptics.tap()
                                Task { await loadMoreGrid() }
                            }
                            .font(.footnote.weight(.medium))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                        .padding(
                            .horizontal, sectionPad(catTV))
                    } else {
                        Button {
                            Haptics.tap()
                            Task { await loadMoreGrid() }
                        } label: {
                            // 整颗胶囊可点（对齐搜索页写法）：
                            // frame/contentShape 进 label，
                            // 不再只有文字那一小块吃点按
                            Text("加载更多")
                                .font(.subheadline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Capsule())
                        }
                        .glassEffect(.clear, in: Capsule())
                        .contentShape(Capsule())
                        .padding(
                            .horizontal, sectionPad(catTV))
                    }
                }
            }
        }
    }

    // MARK: - 数据加载

    /// 首页数据加载（修复轮 17 冷启动加速）：先读落盘
    /// 缓存秒显（分类 + 第一页条目），再后台刷新替换；
    /// 无缓存才走骨架加载态。刷新失败且已有缓存时
    /// 静默保留缓存内容（只记日记），不拿错误打扰用户
    @MainActor
    private func reloadFromModule() async {
        errorText = nil
        guard let provider = store.currentProvider() else {
            loading = false
            categories = []
            items = []
            selectedCategory = ""
            if let message = store.providerError() {
                errorText = message
            }
            return
        }
        var restoredFromCache = false
        if let cached = HomeCatalogCache.load(
            moduleId: provider.manifest.id
        ) {
            categories = cached.categories.filter {
                $0.id != Self.legacyMixedCategoryId
            }
            selectedCategory = categories.contains {
                $0.id == cached.selectedCategory
            } ? cached.selectedCategory
                : (categories.first?.id ?? "")
            items = visibleItems(cached.items)
            itemsModuleId = provider.manifest.id
            // 短视频模式固定推荐流：缓存选中不是固定
            // 分类时缓存条目不顶上，改走分类拉取落固定类
            if shortVideoOn,
               !provider.manifest.shortVideoHomeFeed.isEmpty,
               selectedCategory
                   != provider.manifest.shortVideoHomeFeed {
                selectedCategory =
                    provider.manifest.shortVideoHomeFeed
                items = []
            }
            page = max(1, cached.page)
            hasMore = cached.hasMore
            restoredFromCache = true
            PageDataCache.storeList(
                key: PageDataCache.catalogKey(
                    moduleId: provider.manifest.id,
                    category: selectedCategory
                ),
                items: items, hasMore: hasMore, page: page
            )
            prefetchCovers()
            schedulePrefetchNextPage()
        } else {
            categories = []
            items = []
            selectedCategory = ""
            page = 1
            hasMore = false
        }
        loading = !restoredFromCache
        defer {
            if store.currentSourceId == provider.manifest.id {
                loading = false
            }
        }
        if restoredFromCache, !selectedCategory.isEmpty {
            // 冷启动首帧闸（首条无感播放）：有缓存时
            // 推荐流已按缓存首条起播，分类/第一页并
            // 行刷新推迟到首条撤盖后——旧版开屏即两
            // 路刷新与首条详情/取址抢 JS 池和带宽。
            // 8 秒兜底放行（首条失败/无信号不永久积
            // 压）；切源后旧刷新作废。网格模式无首帧
            // 概念，照常立即刷新
            if showsFeed, !feedFirstFrameLifted {
                let sourceId = provider.manifest.id
                Task { @MainActor in
                    for _ in 0..<80 {
                        if feedFirstFrameLifted
                            || Task.isCancelled { break }
                        try? await Task.sleep(
                            nanoseconds: 100_000_000
                        )
                    }
                    guard store.currentSourceId == sourceId
                    else { return }
                    DiaryStore.shared.add(
                        "冷启动首帧闸放行：分类/第一页刷新启动"
                    )
                    let categoryTask = Task {
                        await refreshCategories()
                    }
                    await loadFirstPage(keepItemsOnFailure: true)
                    await categoryTask.value
                }
                return
            }
            // 并行刷新（修复轮 27，治「打开软件卡」）：
            // 有缓存时分类已知——第一页刷新与分类刷新
            // 两路并发，不再串行等 categories() 回来才
            // 拉第一页（旧版两段网络串行，慢模块下开屏
            // 后还要再等一整轮才换上新内容）
            let categoryTask = Task { await refreshCategories() }
            await loadFirstPage(keepItemsOnFailure: true)
            await categoryTask.value
            return
        }
        do {
            let freshCategories = try await provider.categories(
                timeout: Self.homeCallTimeout
            )
            // 切源后旧源分类表不许落地顶掉新源
            guard store.currentSourceId == provider.manifest.id
            else { return }
            categories = freshCategories
            selectedCategory = shortVideoCategoryId.isEmpty
                ? (categories.first?.id ?? "")
                : shortVideoCategoryId
            if !selectedCategory.isEmpty {
                // loadFirstPage 自己管理 loading，这里先放下外层标记避免叠加
                loading = false
                await loadFirstPage(
                    keepItemsOnFailure: restoredFromCache
                )
            }
        } catch {
            if Self.isCancellation(error) {
                DiaryStore.shared.add(
                    "首页刷新被取消（页面切换/新刷新取代），不记失败"
                )
            } else if !restoredFromCache {
                errorText = error.localizedDescription
            } else {
                DiaryStore.shared.add(
                    "首页后台刷新失败，保留缓存内容：\(error.localizedDescription)"
                )
            }
        }
    }

    /// 分类表单独刷新（修复轮 27）：只换分类表、不动
    /// 已选分类（第一页已按缓存分类并行刷新）；失败
    /// 静默保留缓存分类
    @MainActor
    private func refreshCategories() async {
        guard let provider = store.currentProvider() else { return }
        let moduleId = provider.manifest.id
        // 冷却期停刷（196）：当前分类在退避冷却
        // 时分类表也不打源，保留缓存分类
        if !selectedCategory.isEmpty,
           PageDataCache.cooldownRemaining(
               key: PageDataCache.catalogKey(
                   moduleId: moduleId,
                   category: selectedCategory)) > 0 {
            return
        }
        do {
            let fresh = try await provider.categories(
                timeout: Self.homeCallTimeout
            )
            // 落地对号：刷新期间切了源，旧源分类表
            // 不许写进新源首页（enforce 也会误钉）
            guard store.currentSourceId == moduleId else { return }
            if !fresh.isEmpty {
                categories = fresh
                // 分类表晚到：短视频固定推荐流补钉
                enforceShortVideoCategory()
            }
        } catch {
            if Self.isCancellation(error) {
                DiaryStore.shared.add(
                    "首页分类刷新被取消（页面切换/新刷新取代），保留缓存分类，不记失败"
                )
            } else {
                DiaryStore.shared.add(
                    "首页分类刷新失败，保留缓存分类：\(error.localizedDescription)"
                )
            }
        }
    }

    /// 取消口径（2.2.13，缺陷 5）：SwiftUI .task 随页
    /// 面切换/新刷新被取消时，底层调用以
    /// CancellationError（或归一前的 URLError.cancelled）
    /// 抛出——旧版三处刷新 catch 一律记「刷新失败」，
    /// 日记里累计 4 次假失败（#28–#30、#37）。命中取
    /// 消只记一行取消行，不记失败、不清内容
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError || Task.isCancelled {
            return true
        }
        if let urlError = error as? URLError,
           urlError.code == .cancelled {
            return true
        }
        return false
    }

    /// 条目按 id 去重（修复轮 31）：模块分页可能重叠
    /// （目录变动时上页尾巴重现到下页头），重复 id 进
    /// 网格 ForEach 会让身份错乱、点错条目——替换与
    /// 追加都过一遍，只留第一条
    /// 当前源可见条目（改动11）：去重 + 过滤长按
    /// 「不感兴趣」本机名单。首页各加载路径
    /// （缓存恢复/第一页/分页/预拉/分类缓存）
    /// 统一经这里落地，过滤掉的剧不再顶回来
    private func visibleItems(
        _ list: [DramaItem]
    ) -> [DramaItem] {
        let blocked = settings.notInterestedIds(
            store.currentSourceId)
        guard !blocked.isEmpty else {
            return Self.deduped(list)
        }
        return Self.deduped(list.filter {
            !blocked.contains($0.id)
        })
    }

    static func deduped(_ list: [DramaItem]) -> [DramaItem] {
        var seen = Set<String>()
        seen.reserveCapacity(list.count)
        var result: [DramaItem] = []
        result.reserveCapacity(list.count)
        for item in list where seen.insert(item.id).inserted {
            result.append(item)
        }
        return result
    }

    /// 用户手动刷新首页（下拉/重试，抖音 1.0.15
    /// 换批）：首屏传 refresh=true + seen（当前已
    /// 见 id，推荐流下拉时由流传入池内+已看记录），
    /// 源绕缓存换一批并去重。分类还没拉到（首开失
    /// 败重试）时无从换批，回落整表重载。首开/切源
    /// 的 .task 与后台刷新走 reloadFromModule，不经
    /// 这里、绝不传 refresh
    @MainActor
    private func refreshHomeManually(
        seenIds: [String] = []
    ) async {
        guard store.currentProvider() != nil,
              !selectedCategory.isEmpty else {
            await reloadFromModule()
            return
        }
        let categoryTask = Task { await refreshCategories() }
        await loadFirstPage(
            keepItemsOnFailure: true, refresh: true,
            seenIds: seenIds
        )
        await categoryTask.value
    }

    @MainActor
    private func loadFirstPage(
        keepItemsOnFailure: Bool = false,
        refresh: Bool = false, seenIds: [String] = []
    ) async {
        guard let provider = store.currentProvider(), !selectedCategory.isEmpty else { return }
        firstPageGeneration += 1
        let generation = firstPageGeneration
        loadingMoreToken += 1
        loadingMore = false
        let category = selectedCategory
        // seen 只在手动刷新时组装：调用方给了（推荐
        // 流池内+已看）用调用方的，否则用当前网格条
        // 目 id/sourceId 双写（源按任一认）；切源残留
        // 的旧源条目不算已见。非刷新路径 seen 恒空、
        // provider 不拼 options，参数与旧版一致
        let seen: [String]
        if refresh, !seenIds.isEmpty {
            seen = seenIds
        } else if refresh,
                  itemsModuleId == provider.manifest.id {
            seen = items.flatMap { [$0.id, $0.sourceId] }
        } else {
            seen = []
        }
        // 本轮条目归属先认领：落地守门靠它识别
        // 期间切源（onChange 已把 itemsModuleId
        // 改成新源，旧响应对不上号直接丢弃）
        itemsModuleId = provider.manifest.id
        loadMoreErrorText = nil
        loading = true
        errorText = nil
        defer { if generation == firstPageGeneration { loading = false } }
        // 冷却期停刷（196 爱奇艺风云榜截图）：
        // 源说暂停约73秒，宿主下拉/重试/切回/
        // 冷启动都不再打，只显缓存/落盘旧榜+
        // 剩余秒数；到期下一次进页自动放行
        let cacheKey = PageDataCache.catalogKey(
            moduleId: provider.manifest.id,
            category: category)
        let cooling = PageDataCache
            .cooldownRemaining(key: cacheKey)
        if cooling > 0 {
            if items.isEmpty,
               let stale = PageDataCache
                   .staleList(key: cacheKey),
               !stale.items.isEmpty {
                items = visibleItems(stale.items)
                itemsModuleId = provider.manifest.id
                page = max(1, stale.page)
                hasMore = stale.hasMore
                prefetchCovers()
            }
            errorText = "源请求冷却中，约\(cooling)秒后"
                + "可刷新（期间显示缓存）"
            DiaryStore.shared.add(
                "首页分类冷却期停刷："
                    + "\(provider.manifest.id)/\(category)"
                    + " 剩\(cooling)秒，显缓存不打源")
            return
        }
        do {
            let result = try await provider.catalogPage(
                page: 1, category: category,
                refresh: refresh, seen: seen,
                timeout: Self.homeCallTimeout
            )
            // 已被更新的第一页请求取代/切了分类/切了
            // 源：旧响应直接丢弃，不覆盖新分类条目
            guard generation == firstPageGeneration,
                  selectedCategory == category,
                  itemsModuleId == provider.manifest.id
            else { return }
            // 换批后 seen 把新批全过滤掉（源只过滤不
            // 补拉时可能）：保留当前批不给空白首页，
            // 下次下拉 refreshSeq 再递增换下一批
            if refresh, result.items.isEmpty, !items.isEmpty {
                DiaryStore.shared.add(
                    "首页手动刷新换批为空（seen 去重后无新条目），保留当前内容"
                )
                await fillGridFirstScreen()
                return
            }
            // 源冷却/失败回空+警告（195 爱奇艺风云
            // 榜分类截图）：192 只修了榜单页，首页
            // 分类仍拿空结果覆盖已有条目整页空白、
            // 还把空条目落盘污染冷启动缓存。现保留
            // 当前条目，无当前条目读落盘旧榜兜底，
            // 只摆警告横幅；警告/空结果一律记日记
            // （旧版首页警告不记日记，查不到原因）
            if result.items.isEmpty,
               !result.warning.isEmpty {
                PageDataCache.noteCooldown(
                    key: cacheKey, warning: result.warning)
                errorText = result.warning
                if !items.isEmpty,
                   itemsModuleId == provider.manifest.id {
                    DiaryStore.shared.add(
                        "首页分类刷新回空保留缓存："
                            + "\(provider.manifest.id)/"
                            + "\(category) "
                            + result.warning)
                } else if let stale = PageDataCache
                    .staleList(key: PageDataCache
                        .catalogKey(
                            moduleId: provider.manifest.id,
                            category: category)),
                    !stale.items.isEmpty {
                    items = visibleItems(stale.items)
                    itemsModuleId = provider.manifest.id
                    page = max(1, stale.page)
                    hasMore = stale.hasMore
                    prefetchCovers()
                    DiaryStore.shared.add(
                        "首页分类刷新回空显落盘旧榜："
                            + "\(provider.manifest.id)/"
                            + "\(category) "
                            + result.warning)
                } else {
                    items = []
                    hasMore = false
                    DiaryStore.shared.add(
                        "首页分类刷新回空无缓存兜底："
                            + "\(provider.manifest.id)/"
                            + "\(category) "
                            + result.warning)
                }
                return
            }
            if result.items.isEmpty {
                DiaryStore.shared.add(
                    "首页分类回空（无警告）："
                        + "\(provider.manifest.id)/"
                        + "\(category)")
            }
            items = visibleItems(result.items)
            if result.warning.isEmpty {
                PageDataCache.clearCooldown(key: cacheKey)
            } else {
                // 警告带冷却先记账再填满/预拉（196
                // 核验）：旧版记账在填满之后，冷却
                // 期先把第2/3页和预拉全打完
                PageDataCache.noteCooldown(
                    key: cacheKey, warning: result.warning)
            }
            // 换批成功通知推荐流整池重置到新批；旧批
            // 预拉的下一页作废，防新旧批拼接
            if refresh { feedRefreshGeneration += 1 }
            clearPrefetchedNext()
            itemsModuleId = provider.manifest.id
            page = 1
            hasMore = result.hasMore
            prefetchCovers()
            // 网格首屏填满：源一页不够一屏时串行续
            // 拉到目标条数，首屏一次显示齐全（期间
            // 页脚骨架行、不转圈）；填满后再落盘，
            // 下次冷启动缓存即满屏。相邻分类预拉排
            // 填满之后，不与首屏续拉抢 JS 池
            await fillGridFirstScreen()
            guard generation == firstPageGeneration,
                  selectedCategory == category,
                  itemsModuleId == provider.manifest.id
            else { return }
            // 真随机（改动11，默认开）：网格首页推荐
            // 每轮第一页（含下拉换批/切分类）落地后
            // 整批真洗牌，不固定源顺序；推荐流保持
            // 源官方顺序 + seen 换批，不在此洗牌打
            // 乱首条起播。洗牌后落盘，下次冷启动秒
            // 显的也是这一批随机序、后台刷新再换
            if settings.homeTrueRandom,
               stationMode == .grid, items.count > 1 {
                items.shuffle()
            }
            PageDataCache.storeList(
                key: PageDataCache.catalogKey(
                    moduleId: provider.manifest.id,
                    category: category
                ),
                items: items, hasMore: hasMore, page: page
            )
            prefetchNeighborCategory()
            schedulePrefetchNextPage()
            // 首页载荷落盘（修复轮 17）：下次冷启动
            // 秒显；空条目绝不落盘（195：空结果落
            // 盘会把上次好缓存覆盖成冷启动空白，
            // load 侧虽拒空载荷，旧好缓存也已丢）
            if !items.isEmpty {
                HomeCatalogCache.save(
                    moduleId: provider.manifest.id,
                    payload: HomeCatalogCache.Payload(
                        categories: categories,
                        selectedCategory: selectedCategory,
                        items: items,
                        hasMore: hasMore,
                        page: page
                    )
                )
            }
            if !result.warning.isEmpty {
                errorText = result.warning
                DiaryStore.shared.add(
                    "首页分类警告："
                        + "\(provider.manifest.id)/"
                        + "\(category) " + result.warning)
            }
        } catch {
            guard generation == firstPageGeneration,
                  selectedCategory == category,
                  itemsModuleId == provider.manifest.id
            else { return }
            if Self.isCancellation(error) {
                // 取消不是失败（2.2.13，缺陷 5）：被取
                // 消的刷新不许清条目、不许记失败行
                DiaryStore.shared.add(
                    "首页第一页刷新被取消（页面切换/新刷新取代），保留现有内容，不记失败"
                )
            } else if keepItemsOnFailure, !items.isEmpty {
                // 后台刷新失败：保留已显示的缓存内容
                // 静默不打扰，只记日记（195 补模块/
                // 分类，旧版日记查不到是哪家哪类）
                DiaryStore.shared.add(
                    "首页第一页刷新失败，保留缓存内容："
                        + "\(provider.manifest.id)/"
                        + "\(category) "
                        + error.localizedDescription)
                // 缓存条目不满屏时试续拉填满（失败即
                // 停，页脚留「加载更多」手动重试，
                // 不因刷新失败就整屏只有几格+转圈）
                await fillGridFirstScreen()
            } else if let stale = PageDataCache
                .staleList(key: PageDataCache.catalogKey(
                    moduleId: provider.manifest.id,
                    category: category)),
                !stale.items.isEmpty {
                // 无当前条目但有落盘旧榜（195）：显
                // 旧榜+失败横幅，不整页空白
                items = visibleItems(stale.items)
                itemsModuleId = provider.manifest.id
                page = max(1, stale.page)
                hasMore = stale.hasMore
                errorText = error.localizedDescription
                prefetchCovers()
                DiaryStore.shared.add(
                    "首页第一页刷新失败显落盘旧榜："
                        + "\(provider.manifest.id)/"
                        + "\(category) "
                        + error.localizedDescription)
            } else {
                errorText = error.localizedDescription
                items = []
                hasMore = false
                DiaryStore.shared.add(
                    "首页第一页刷新失败无缓存兜底："
                        + "\(provider.manifest.id)/"
                        + "\(category) "
                        + error.localizedDescription)
            }
        }
    }

    /// 网格加载更多统一入口（尾格触发/页脚点按）：
    /// 条目不满首屏目标走填满串行续拉，已满只拉
    /// 一页（后续页靠预拉缓存消费）
    @MainActor
    private func loadMoreGrid() async {
        if items.count < Self.gridFillTarget {
            await fillGridFirstScreen()
        } else {
            await loadNextPage()
        }
    }

    /// 网格首屏填满：第一页条数不够一屏时串行续
    /// 拉下一页直到目标条数/无更多/失败即停。只
    /// 网格模式；切分类/切源/切展示模式即停（代
    /// 次+分类+模块三重守门在 loadNextPage 内）。
    /// 串行单路、不扇出，源保护口径不变
    @MainActor
    private func fillGridFirstScreen() async {
        guard stationMode == .grid,
              hasMore, items.count < Self.gridFillTarget,
              !items.isEmpty else { return }
        // 同批同分类已在填：不重入；换批/切分类后
        // 新填满接管，旧循环下一轮凭令牌退出
        if fillingGrid,
           fillingGeneration == firstPageGeneration,
           fillingCategory == selectedCategory { return }
        fillingToken += 1
        let token = fillingToken
        fillingGrid = true
        fillingGeneration = firstPageGeneration
        fillingCategory = selectedCategory
        defer {
            if token == fillingToken { fillingGrid = false }
        }
        let startCount = items.count
        var extraPages = 0
        while hasMore, items.count < Self.gridFillTarget,
              extraPages < Self.gridFillMaxExtraPages,
              stationMode == .grid, token == fillingToken {
            let grew = await loadNextPage()
            extraPages += 1
            // 失败即停（页脚留重试）；全重复/空页
            // 页码已推进、hasMore 还在时继续续拉，
            // 受 extraPages 上限封顶，不因一页全
            // 重复就首屏不满停死
            if !grew { break }
        }
        if items.count > startCount {
            DiaryStore.shared.add(
                "网格首屏填满：\(startCount)→\(items.count) 条（续拉 \(extraPages) 页）"
            )
        }
    }

    /// 拉下一页并拼上。返回是否成功拼入（填满循环
    /// 据此决定是否续拉）
    @MainActor
    @discardableResult
    private func loadNextPage() async -> Bool {
        guard let provider = store.currentProvider(), hasMore, !loadingMore else { return false }
        let category = selectedCategory
        let next = page + 1
        let generation = firstPageGeneration
        loadMoreErrorText = nil
        // 预拉命中（分类+页码+模块+代次全对号）：
        // 直接拼上，不转圈、不等网络
        if prefetchedNextCategory == category,
           prefetchedNextPage == next,
           prefetchedNextModuleId == provider.manifest.id,
           prefetchedNextGeneration == generation,
           !prefetchedNextItems.isEmpty {
            items = visibleItems(items + prefetchedNextItems)
            page = next
            hasMore = prefetchedNextHasMore
            prefetchedNextItems = []
            prefetchedNextPage = 0
            prefetchedNextModuleId = ""
            prefetchedNextGeneration = -1
            prefetchCovers()
            schedulePrefetchNextPage()
            return true
        }
        loadingMoreToken += 1
        let token = loadingMoreToken
        loadingMore = true
        defer {
            if token == loadingMoreToken {
                loadingMore = false
            }
        }
        // 同页预拉在途：等它到货消费，不另发同页
        // 请求抢 JS 池（旧版两路同页、预拉睡醒见
        // loadingMore 作废，直拉白等一整轮）
        if prefetchingNext, prefetchingCategory == category,
           prefetchingPage == next,
           let task = prefetchNextTask {
            await task.value
            guard generation == firstPageGeneration,
                  selectedCategory == category,
                  itemsModuleId == provider.manifest.id
            else { return false }
            if prefetchedNextCategory == category,
               prefetchedNextPage == next,
               prefetchedNextModuleId == provider.manifest.id,
               prefetchedNextGeneration == generation,
               !prefetchedNextItems.isEmpty {
                items = visibleItems(items + prefetchedNextItems)
                page = next
                hasMore = prefetchedNextHasMore
                prefetchedNextItems = []
                prefetchedNextPage = 0
                prefetchedNextModuleId = ""
                prefetchedNextGeneration = -1
                prefetchCovers()
                loadingMore = false
                schedulePrefetchNextPage()
                return true
            }
            // 预拉失败/空页：落到下面直拉一次
        }
        // 冷却期不续拉（196）
        if PageDataCache.cooldownRemaining(
            key: PageDataCache.catalogKey(
                moduleId: provider.manifest.id,
                category: category)) > 0 {
            return false
        }
        do {
            let result = try await provider.catalogPage(
                page: next, category: category,
                timeout: Self.homeCallTimeout
            )
            // 加载更多期间切了分类/刷新换批：旧页不
            // 许拼进新分类/新批（代次守门补齐，与预
            // 拉同口径）
            guard generation == firstPageGeneration,
                  selectedCategory == category,
                  itemsModuleId == provider.manifest.id else { return false }
            if !result.warning.isEmpty {
                PageDataCache.noteCooldown(
                    key: PageDataCache.catalogKey(
                        moduleId: provider.manifest.id,
                        category: category),
                    warning: result.warning)
            }
            items = visibleItems(items + result.items)
            page = next
            hasMore = result.hasMore
            if !result.warning.isEmpty {
                loadMoreErrorText = result.warning
            }
            prefetchCovers()
            loadingMore = false
            schedulePrefetchNextPage()
            return true
        } catch {
            // 切分类/切源后旧分页失败不许写新页脚
            guard generation == firstPageGeneration,
                  selectedCategory == category,
                  itemsModuleId == provider.manifest.id
            else { return false }
            if items.isEmpty {
                errorText = error.localizedDescription
            } else {
                // 页脚就地显错误+重试，不只记日记
                loadMoreErrorText = error.localizedDescription
                DiaryStore.shared.add(
                    "首页加载更多失败，保留现有内容：\(error.localizedDescription)"
                )
            }
            return false
        }
    }

    /// 后台预拉下一页（只网格、单路串行、延迟 0.4
    /// 秒避开当前页封面渲染）：滚到尾部时 loadNextPage
    /// 直接消费缓存。切类别/切源后旧预拉作废
    @MainActor
    private func schedulePrefetchNextPage() {
        // 首屏未满时不预拉：填满循环串行直拉驱动，
        // 预拉的 0.4 秒延迟只会拖慢填满；满屏后才
        // 预拉下一页供滚动消费
        guard stationMode == .grid, hasMore, !prefetchingNext, !loadingMore,
              items.count >= Self.gridFillTarget,
              let provider = store.currentProvider(),
              !provider.manifest.noPrefetch else { return }
        let category = selectedCategory
        let next = page + 1
        // 冷却期不预拉下一页（196）
        guard PageDataCache.cooldownRemaining(
            key: PageDataCache.catalogKey(
                moduleId: provider.manifest.id,
                category: category)) == 0
        else { return }
        guard !(prefetchedNextCategory == category
            && prefetchedNextPage == next
            && !prefetchedNextItems.isEmpty) else { return }
        let moduleId = provider.manifest.id
        // 第一页代次守门：手动刷新换批后旧批在途预拉
        // 回来不许回填下一页缓存（新旧批拼接）
        let generation = firstPageGeneration
        prefetchingNext = true
        prefetchingCategory = category
        prefetchingPage = next
        prefetchingGeneration = generation
        prefetchNextTask = Task { @MainActor in
            defer {
                // 切源/切分类已取消并清标记、可能已
                // 排新预拉：旧任务收尾不许清新标记
                if prefetchingGeneration == generation {
                    prefetchingNext = false
                    prefetchingCategory = ""
                    prefetchingPage = 0
                    prefetchingGeneration = -1
                    prefetchNextTask = nil
                }
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            // 不再因 loadingMore 作废：尾格触发的
            // loadNextPage 正等本任务到货消费，作废
            // 只会逼它另发同页请求再等一轮。页码已
            // 被直拉推进时 page+1 守门自然丢弃
            guard store.currentSourceId == moduleId,
                  selectedCategory == category,
                  generation == firstPageGeneration,
                  page + 1 == next, hasMore,
                  PageDataCache.cooldownRemaining(
                      key: PageDataCache.catalogKey(
                          moduleId: moduleId,
                          category: category)) == 0
            else { return }
            if let result = try? await provider.catalogPage(
                page: next, category: category,
                timeout: Self.homeCallTimeout
            ), selectedCategory == category,
               generation == firstPageGeneration,
               page + 1 == next,
               store.currentSourceId == moduleId {
                if !result.warning.isEmpty {
                    PageDataCache.noteCooldown(
                        key: PageDataCache.catalogKey(
                            moduleId: moduleId,
                            category: category),
                        warning: result.warning)
                }
                prefetchedNextCategory = category
                prefetchedNextPage = next
                prefetchedNextItems = visibleItems(result.items)
                prefetchedNextHasMore = result.hasMore
                prefetchedNextModuleId = moduleId
                prefetchedNextGeneration = generation
                // 下一页条目已预拉，封面顺带低优先预取
                // 前 36 张（约下一屏半）：拼上网格时封面
                // 已在缓存，不再整页灰格等下载（可见格
                // 高优先排其前）；像素与格子同口径
                CoverImageCache.prefetch(
                    urls: prefetchedNextItems.prefix(36)
                        .compactMap { CoverURL.make($0.coverURL) },
                    maxPixelSize: gridCoverPixelSize
                )
            }
        }
    }

    /// 清预拉缓存并取消在途预拉（切源/切分类/
    /// 第一页落地共用）：标记一并清，旧任务收尾
    /// 靠 prefetchingGeneration 对号不误清新标记
    private func clearPrefetchedNext() {
        prefetchedNextCategory = ""
        prefetchedNextPage = 0
        prefetchedNextItems = []
        prefetchedNextHasMore = false
        prefetchedNextModuleId = ""
        prefetchedNextGeneration = -1
        prefetchNextTask?.cancel()
        prefetchNextTask = nil
        prefetchingNext = false
        prefetchingCategory = ""
        prefetchingPage = 0
        prefetchingGeneration = -1
    }

    /// 切类别统一入口（点胶囊/左右滑共用）：缓存新
    /// 鲜（90 秒内）直接上屏不再发请求，只预拉相邻
    /// 类别与下一页；缓存旧/无缓存才后台刷新第一页
    @MainActor
    private func selectCategory(_ categoryId: String) {
        // 短视频固定推荐流：分类只许钉在 homeFeed，
        // 任何入口都切不走
        if shortVideoOn,
           categoryId != store.currentModule?.manifest?
            .shortVideoHomeFeed {
            Haptics.selection()
            return
        }
        // 重点击当前分类：震动 + 重拉第一页（不传
        // refresh 换批，内容不跳批），不再静默吞掉；
        // 已在加载中只震动、不叠发请求
        guard selectedCategory != categoryId else {
            Haptics.selection()
            if !loading {
                Task {
                    await loadFirstPage(keepItemsOnFailure: true)
                }
            }
            return
        }
        Haptics.selection()
        // 任何切换先作废在途第一页：新鲜缓存路径
        // 不发新请求，旧分类慢响应回来也凭代次
        // 丢弃，不许顶回已切走的分类
        firstPageGeneration += 1
        clearPrefetchedNext()
        loadMoreErrorText = nil
        withAnimation(GlassAnim.select) {
            selectedCategory = categoryId
        }
        loadingMoreToken += 1
        loadingMore = false
        if applyCachedCategory(categoryId) {
            // 新鲜缓存直接上屏：复位旧分类的
            // loading，不让骨架/尾格守门一直挡着
            loading = false
            if items.count < Self.gridFillTarget, hasMore {
                Task { @MainActor in
                    await fillGridFirstScreen()
                    prefetchNeighborCategory()
                    schedulePrefetchNextPage()
                }
            } else {
                prefetchNeighborCategory()
                schedulePrefetchNextPage()
            }
        } else {
            // 先落 loading 挡尾格抢拉旧缓存下一页，
            // 第一页落地自带填满
            loading = true
            Task { await loadFirstPage(keepItemsOnFailure: true) }
        }
    }

    /// 左右滑切类别：左滑下一类、右滑上一类；横向
    /// 位移 >70 且两倍于纵向才算，防与纵滚/点按误触
    @MainActor
    private func handleCategorySwipe(_ translation: CGSize) {
        guard stationMode == .grid, categories.count > 1,
              abs(translation.width) > 70,
              abs(translation.width) > abs(translation.height) * 2,
              Date().timeIntervalSince(lastCategorySwipe) > 0.5,
              let index = categories.firstIndex(
                  where: { $0.id == selectedCategory }
              ) else { return }
        let target = translation.width < 0 ? index + 1 : index - 1
        guard categories.indices.contains(target) else { return }
        lastCategorySwipe = Date()
        // build272 滑切跨大类时大类跟随新分类
        // 自动归类，子类行不留在旧大类
        selectedMajorName = nil
        selectCategory(categories[target].id)
    }

    /// 封面预取（修复轮 15，F4；夜班精简改窗口式）：
    /// 只预取可见区后约 30 条——旧版全量预取已加载
    /// 全部条目，分页越深预取越多、把内存缓存常年
    /// 顶满并与播放抢带宽/解码。第一页（page==1，
    /// 含冷启动缓存恢复）窗口从头起；追加页时窗口
    /// 跟最近可见下标走，正好覆盖新拼进来的尾部。
    /// items 本身不做 600 条头部淘汰：网格无滚动锚
    /// 定，删头部会让正在看的位置整体跳变，条目本
    /// 身只是字符串字段、常驻数 MB 级，切断预取放
    /// 大链已拿到主要收益
    /// 切分类缓存先行：命中内存缓存立即上屏（后台
    /// 刷新替换）；未命中清旧分类条目走骨架，不再
    /// 顶着旧分类内容等网络
    /// 返回缓存是否新鲜（90 秒内）：新鲜则切类别
    /// 不再发第一页请求，左右滑来回切零等待
    @MainActor
    private func applyCachedCategory(_ categoryId: String) -> Bool {
        page = 1
        errorText = nil
        // 缓存条目可能是填满后的多页：页码随缓存恢复，
        // 下一页不重拉已显示页（见 PageDataCache.page）
        let cacheKey = PageDataCache.catalogKey(
            moduleId: store.currentSourceId,
            category: categoryId
        )
        if let cached = PageDataCache.list(key: cacheKey),
           !cached.items.isEmpty {
            items = visibleItems(cached.items)
            itemsModuleId = store.currentSourceId
            page = max(1, cached.page)
            hasMore = cached.hasMore
            prefetchCovers()
            return Date().timeIntervalSince(cached.savedAt) < 90
        }
        // 内存缓存未命中/过期读落盘旧榜（195）：
        // 先显旧榜再后台刷新，源冷却回空时 loadFirstPage
        // 保留这份旧榜，不整页空白；返回 false
        // 表示不新鲜、照常发刷新请求
        if let stale = PageDataCache.staleList(
            key: cacheKey), !stale.items.isEmpty {
            items = visibleItems(stale.items)
            itemsModuleId = store.currentSourceId
            page = max(1, stale.page)
            hasMore = stale.hasMore
            prefetchCovers()
            return false
        }
        items = []
        hasMore = false
        return false
    }

    /// 预加载相邻分类第一页（只网格模式、左右两边
    /// 串行各一条、延迟 0.8 秒避开当前页封面/渲染）：
    /// 左右滑切过去即缓存秒显。已有缓存不发请求，
    /// 串行不扇出、源保护
    @MainActor
    private func prefetchNeighborCategory() {
        // 网页播放多平台源的相邻分类是另一平台，
        // 预拉等于额外打一家官方接口，跳过；源声
        // 明 noPrefetch 同样跳过（防封口径）
        guard stationMode == .grid,
              let provider = store.currentProvider(),
              !provider.manifest.noPrefetch,
              !provider.manifest.hasOffHostPlayback,
              let index = categories.firstIndex(
                  where: { $0.id == selectedCategory }
              ) else { return }
        let moduleId = provider.manifest.id
        let current = selectedCategory
        let neighbors = [index + 1, index - 1]
            .filter { categories.indices.contains($0) }
            .map { categories[$0].id }
            .filter {
                PageDataCache.list(
                    key: PageDataCache.catalogKey(
                        moduleId: moduleId, category: $0
                    )
                ) == nil
                    && PageDataCache.cooldownRemaining(
                        key: PageDataCache.catalogKey(
                            moduleId: moduleId,
                            category: $0)) == 0
            }
        guard !neighbors.isEmpty else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            for neighbor in neighbors {
                guard store.currentSourceId == moduleId,
                      selectedCategory == current,
                      !loading, !loadingMore else { return }
                if PageDataCache.cooldownRemaining(
                    key: PageDataCache.catalogKey(
                        moduleId: moduleId,
                        category: neighbor)) > 0 {
                    continue
                }
                if let result = try? await provider.catalogPage(
                    page: 1, category: neighbor,
                    timeout: Self.homeCallTimeout
                ) {
                    // 预拉回空+警告记日记（195），
                    // storeList 本就拒空不污染缓存
                    if !result.warning.isEmpty {
                        PageDataCache.noteCooldown(
                            key: PageDataCache.catalogKey(
                                moduleId: moduleId,
                                category: neighbor),
                            warning: result.warning)
                        DiaryStore.shared.add(
                            "首页相邻分类预拉警告："
                                + "\(moduleId)/\(neighbor) "
                                + result.warning)
                    }
                    PageDataCache.storeList(
                        key: PageDataCache.catalogKey(
                            moduleId: moduleId, category: neighbor
                        ),
                        items: visibleItems(result.items),
                        hasMore: result.hasMore
                    )
                }
            }
        }
    }

    private func prefetchCovers(from index: Int? = nil) {
        guard !items.isEmpty else { return }
        if page <= 1, index == nil { lastVisibleIndex = 0 }
        let start = index.map {
            min(max(0, $0), items.count - 1)
        } ?? (page <= 1
            ? 0
            : min(lastVisibleIndex, items.count - 1))
        // 冷启动首帧闸：推荐流撤盖前封面只预取前
        // 6 条（首条封面 + 紧邻几条够看），不与首
        // 条视频抢带宽；撤盖回调再补全量窗口
        // 推荐流只预取紧邻 12 条封面（抖音卡顿修复）：
        // 流内一屏一条，42 条封面下载+解码与影子预热/
        // 整集预下同抢带宽 CPU，滑动掉帧；网格一屏
        // 多条保留 42
        // 网格窗口 36（约下一屏半，build251）：旧版
        // 24 且触发点每 12 条，快滑时预取还没跑到
        // 下一屏格子已上屏、封面名称一起等网络
        let window = showsFeed
            ? (feedFirstFrameLifted ? 12 : 6) : 36
        let end = min(start + window, items.count)
        CoverImageCache.prefetch(
            // 预取认竖版封面：手机竖屏 CatTV 竖卡
            // 与推荐流都用它；横屏横卡的横版图
            // 可见时高优先加载并入缓存，不为横屏
            // 预取双份图抢带宽
            urls: items[start..<end].compactMap {
                CoverURL.make($0.coverURL)
            },
            maxPixelSize: showsFeed ? 384 : gridCoverPixelSize
        )
    }
}

/// 列表格子：封面 + 标题 + 集数（封面为空时用玻璃占位）
/// 236 手机横版大卡（与安卓 459 同口径）：16:9 封面、
/// 集数压图右下、标题 16 单行、副标题 13（简介优先，
/// 无简介回落评分·年份）；大布局保持 2:3 竖卡原样
private struct DramaCell: View, Equatable {
    let item: DramaItem
    /// 豆瓣评分（build267）：源内匹配才有值，
    /// 有才显豆瓣徽章、没有不编（回落源评分）
    var doubanRate: Double? = nil
    var moduleId: String = ""
    // 模糊状态进 Equatable 比较：.equatable() 启用
    // 后眼睛开关切换靠这三项触发重算，不被跳过
    var blurMode: String = "off"
    var blurButton: Bool = false
    var blurAll: Bool = false
    var coverPixelSize: CGFloat = 384
    var wide: Bool = false

    /// 副标题：横版简介优先、无简介评分·年份；
    /// 竖版集数（集数已压图时不重复占行）
    private var subtitle: String {
        if wide {
            if !item.desc.isEmpty { return item.desc }
            return [item.ratingText, item.year]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
        }
        return item.totalEpisodes > 0
            ? "共 \(item.totalEpisodes) 集" : ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: wide ? 8 : 6) {
            cover
            titleText
            subtitleText
        }
    }

    private var cover: some View {
        // 封面框（修复轮 31 改 CoverFrame）：比例定
        // 死 + 图层强制裁切；轮 29 补修的 overlay 写
        // 法仍被图片撑出格外、串格误点，本框颜色层
        // 定框、图层定界，详见 CoverFrame 注释
        CoverFrame(
            // build265：横卡优先源给的横版图；
            // 短剧混在横版网格时改 3:4 竖版封面
            // 呈现（16:9 硬裁竖图只剩中间一条，
            // 3:4 少裁且行高可控），整类短剧已
            // 在网格层走竖卡、不进这里
            coverURL: wide && !item.isShortDrama
                ? item.wideCoverURL : item.coverURL,
            cornerRadius: wide ? 12 : 14,
            maxPixelSize: coverPixelSize,
            aspectRatio: wide
                ? (item.isShortDrama
                    ? 3.0 / 4.0 : 16.0 / 9.0)
                : 2.0 / 3.0)
            .coverBlur(source: moduleId, explore: true)
            .overlay(alignment: .bottomTrailing) {
                episodeBadge
            }
            .overlay(alignment: .topLeading) {
                ratingBadge
            }
    }

    /// 集数角标（236 参考图）：横版压封面右下，
    /// 白字黑半透底；竖版集数在副标题行、不压图
    @ViewBuilder
    private var episodeBadge: some View {
        if wide && item.totalEpisodes > 0 {
            Text("共\(item.totalEpisodes)集")
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Color.black.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: 6))
                .padding(8)
        }
    }

    /// 评分角标（build265 CatTV，build267 豆
    /// 瓣优先）：豆瓣匹配评分绿徽章、否则源给
    /// 评分才显，压封面左上；两者皆无不占位
    /// 不假造
    @ViewBuilder
    private var ratingBadge: some View {
        if let doubanRate {
            Text("豆瓣 "
                + String(format: "%.1f", doubanRate))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Color.green.opacity(0.85),
                    in: RoundedRectangle(cornerRadius: 6))
                .padding(8)
                .allowsHitTesting(false)
        } else if !item.ratingText.isEmpty {
            HStack(spacing: 2) {
                Image(systemName: "star.fill")
                Text(item.ratingText)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Color.black.opacity(0.45),
                in: RoundedRectangle(cornerRadius: 6))
            .padding(8)
            .allowsHitTesting(false)
        }
    }

    private var titleText: some View {
        Text(item.title)
            .font(wide
                ? .system(size: 16, weight: .medium)
                : .footnote.weight(.medium))
            .foregroundStyle(.primary)
            // 竖版预留两行高度（修复轮 15，UI-3）：
            // 一行标题与两行标题的格子等高，网格行
            // 对齐；横版单行省略保行高齐（安卓同）
            .lineLimit(
                wide ? 1 : 2, reservesSpace: !wide)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var subtitleText: some View {
        // 副标题行恒占位（无内容透明）：与骨架格
        // 等高，真实内容落地不跳版、行高齐
        Text(subtitle.isEmpty ? "占位" : subtitle)
            .font(wide ? .system(size: 13) : .caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(subtitle.isEmpty ? 0 : 1)
    }
}

/// 首页加载骨架（修复轮 17）：与真实网格同列宽的占位
/// 格子（封面块 + 标题条），轻微呼吸透明度；只在无
/// 缓存冷启动的加载期出现，有缓存时直接秒显内容
/// 单个骨架格（首屏骨架与网格页脚加载行共用）；
/// 236 手机横版骨架与横版大卡同形（16:9 + 大标题条），
/// 搜索/榜单页不传 wide、保持竖版骨架原样
struct HomeSkeletonCell: View {
    var wide: Bool = false

    var body: some View {
        // 与 DramaCell 等高：封面比例 + 标题行 +
        // 副标题行，骨架→真实不跳版
        VStack(alignment: .leading, spacing: wide ? 8 : 6) {
            RoundedRectangle(cornerRadius: wide ? 12 : 14)
                .fill(.quaternary)
                .aspectRatio(
                    wide ? 16.0 / 9.0 : 2.0 / 3.0,
                    contentMode: .fit)
            titleBars
            RoundedRectangle(cornerRadius: 4)
                .fill(.quaternary)
                .frame(width: 56, height: wide ? 14 : 12)
        }
    }

    @ViewBuilder
    private var titleBars: some View {
        if wide {
            RoundedRectangle(cornerRadius: 4)
                .fill(.quaternary)
                .frame(height: 16)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(.quaternary)
                    .frame(height: 12)
                RoundedRectangle(cornerRadius: 4)
                    .fill(.quaternary)
                    .frame(width: 72, height: 12)
            }
            .frame(height: 34, alignment: .topLeading)
        }
    }
}

struct HomeSkeletonGrid: View {
    var minimumWidth: CGFloat = 104
    var wide: Bool = false
    /// 横版骨架列数与真实网格同设置（改动11）
    var wideColumns: Int = 2
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @State private var pulsing = false

    private var columns: [GridItem] {
        if wide, wideColumns > 0 {
            return Array(
                repeating: GridItem(.flexible(), spacing: 12),
                count: wideColumns)
        }
        // wideColumns=0：大布局自适应横卡列宽，
        // 与真实网格 homeGridColumns 同口径
        return [GridItem(
            .adaptive(minimum: minimumWidth), spacing: 12)]
    }

    var body: some View {
        LazyVGrid(
            columns: columns,
            spacing: wide ? 18 : 14
        ) {
            ForEach(0..<9, id: \.self) { _ in
                HomeSkeletonCell(wide: wide)
            }
        }
        .opacity(pulsing && !reduceMotion ? 0.55 : 1)
        .animation(
            reduceMotion ? nil
                : .easeInOut(duration: 0.9)
                    .repeatForever(autoreverses: true),
            value: pulsing
        )
        .onAppear { if !reduceMotion { pulsing = true } }
    }
}

/// 推荐流冷启动骨架：全屏深色渐变 + 底部信息胶囊
/// 占位条，呼吸透明度；与真实流同布局，条目到货
/// 切流不跳变。绝不纯黑、绝不转圈
private struct FeedColdSkeleton: View {
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: [Color(white: 0.16), Color(white: 0.05)],
                startPoint: .top, endPoint: .bottom
            )
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(.white.opacity(0.35))
                    .frame(width: 140, height: 14)
                RoundedRectangle(cornerRadius: 5)
                    .fill(.white.opacity(0.25))
                    .frame(width: 44, height: 12)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.white.opacity(0.18), in: Capsule())
            .padding(.horizontal, 16)
            .padding(.bottom, 96)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .opacity(pulsing && !reduceMotion ? 0.7 : 1)
        .animation(
            reduceMotion ? nil
                : .easeInOut(duration: 0.9)
                    .repeatForever(autoreverses: true),
            value: pulsing
        )
        .onAppear { if !reduceMotion { pulsing = true } }
    }
}

/// 页面数据内存缓存（界面加载优化）：分类/榜单/
/// 搜索第一页、详情选集、搜索联想按源隔离缓存
/// 10 分钟。命中先上屏、后台刷新替换（内容及时
/// 靠刷新、不靠等网络）；条数封顶防常驻膨胀。
/// 只在主线程读写（各页加载链都在 MainActor）
@MainActor
enum PageDataCache {
    struct ListEntry {
        var items: [DramaItem]
        var hasMore: Bool
        var savedAt: Date
        /// 条目已拉到的页码（网格填满多页缓存恢复用；
        /// 搜索/榜单只存第一页，默认 1 不受影响）
        var page: Int = 1
    }
    struct DetailEntry {
        var drama: DramaItem
        var chapters: [ChapterItem]
        var savedAt: Date
    }
    private static var lists: [String: ListEntry] = [:]
    private static var details: [String: DetailEntry] = [:]
    private static var suggestions: [String: (words: [String], savedAt: Date)] = [:]
    private static let ttl: TimeInterval = 600

    /// 源更新/卸载后失效该源全部页面缓存：旧版分类/
    /// 详情/搜索结果不许顶上新源（网飞猫旧推荐分类、
    /// 爱优腾旧选集就是这么残留的），下次进页按新
    /// 源重拉；只清内存，不打网络
    static func invalidate(moduleId: String) {
        let prefix = moduleId + "|"
        // 落盘旧榜同清（192），新源不顶旧榜
        for key in UserDefaults.standard
            .dictionaryRepresentation().keys
        where key.hasPrefix("pageCacheStale|" + prefix) {
            UserDefaults.standard.removeObject(forKey: key)
        }
        var cooldowns = UserDefaults.standard.dictionary(
            forKey: "pageCacheCooldown")
            as? [String: Double] ?? [:]
        cooldowns = cooldowns.filter {
            !$0.key.hasPrefix(prefix)
        }
        UserDefaults.standard.set(
            cooldowns, forKey: "pageCacheCooldown")
        lists = lists.filter { !$0.key.hasPrefix(prefix) }
        details = details.filter { !$0.key.hasPrefix(prefix) }
        suggestions = suggestions.filter {
            !$0.key.hasPrefix(prefix)
        }
    }

    /// 清缓存全清（181 合并核验）：设置页清理
    /// 缓存时页面内存缓存一并清，旧版只清磁盘
    /// 与封面，分类/详情/搜索结果仍顶旧缓存
    static func clearAll() {
        lists = [:]
        details = [:]
        suggestions = [:]
        UserDefaults.standard.removeObject(
            forKey: "pageCacheCooldown")
        // 落盘旧榜同清（195）：设置页清缓存后冷
        // 启动不许再顶旧榜/旧分类
        for key in UserDefaults.standard
            .dictionaryRepresentation().keys
        where key.hasPrefix("pageCacheStale|") {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    static func catalogKey(moduleId: String, category: String) -> String {
        "\(moduleId)|cat|\(category)"
    }
    static func searchKey(moduleId: String, query: String) -> String {
        // 键先 trim 再小写：「 剧名 」与「剧名」同一缓存，
        // 不因首尾空白各存一份、重搜不命中
        let text = query.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).lowercased()
        return "\(moduleId)|search|\(text)"
    }
    static func rankingKey(moduleId: String, ranking: String) -> String {
        "\(moduleId)|rank|\(ranking)"
    }
    static func detailKey(
        moduleId: String, sourceId: String, title: String = ""
    ) -> String {
        // sourceId 为空时拼标题兜底：否则同源所有空 id
        // 条目共用一个键，重进任意一部都串上另一部的选集
        let id = sourceId.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        if !id.isEmpty {
            return "\(moduleId)|detail|\(id)"
        }
        let name = title.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).lowercased()
        return "\(moduleId)|detail|title|\(name)"
    }
    static func suggestionsKey(moduleId: String, query: String) -> String {
        let text = query.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).lowercased()
        return "\(moduleId)|sug|\(text)"
    }

    static func list(key: String) -> ListEntry? {
        for candidate in migratedKeys(for: key) {
            if let entry = lists[candidate],
               Date().timeIntervalSince(entry.savedAt) < ttl {
                if candidate != key {
                    lists[key] = entry
                }
                return entry
            }
        }
        return nil
    }

    /// 冷却账本（196）：源警告说退避冷却约 N
    /// 秒，宿主就真停刷 N 秒——旧版只摆红字，
    /// 下拉/重点击/切回/预拉照常打，冷却被
    /// 反复刷新续命。按缓存键落盘，跨进页/
    /// 冷启动生效；到期自动放行，成功落盘清账
    static func noteCooldown(key: String, warning: String) {
        guard warning.contains("冷却")
                || warning.contains("退避")
                || warning.contains("暂停请求")
                || warning.contains("暂停该类")
        else { return }
        var seconds = 60.0
        func number(before unit: String) -> Double {
            guard let range = warning.range(of: unit)
            else { return 0 }
            let head = warning[..<range.lowerBound]
            let digits = head.reversed().prefix {
                $0.isNumber || $0 == "."
            }.reversed()
            return Double(String(digits)) ?? 0
        }
        let parsed = number(before: "分钟") * 60
            + (warning.contains("分钟")
                ? 0 : number(before: "分") * 60)
            + number(before: "秒")
        if parsed > 0 {
            seconds = min(max(parsed, 5), 3600)
        }
        var dict = UserDefaults.standard.dictionary(
            forKey: "pageCacheCooldown")
            as? [String: Double] ?? [:]
        // cat/rank/triple/单源同榜冷却互通（196
        // 核验）：迁移候选键全记，任一入口记的
        // 冷却另一入口都看得见；只延长不缩短
        let until = Date().timeIntervalSince1970 + seconds
        for candidate in migratedKeys(for: key) {
            dict[candidate] = max(
                dict[candidate] ?? 0, until)
        }
        UserDefaults.standard.set(
            dict, forKey: "pageCacheCooldown")
    }

    static func cooldownRemaining(key: String) -> Int {
        let dict = UserDefaults.standard.dictionary(
            forKey: "pageCacheCooldown")
            as? [String: Double] ?? [:]
        let until = migratedKeys(for: key)
            .compactMap { dict[$0] }.max() ?? 0
        let remain = until - Date().timeIntervalSince1970
        return remain > 0 ? Int(remain.rounded(.up)) : 0
    }

    static func clearCooldown(key: String) {
        var dict = UserDefaults.standard.dictionary(
            forKey: "pageCacheCooldown")
            as? [String: Double] ?? [:]
        var changed = false
        for candidate in migratedKeys(for: key) {
            if dict.removeValue(forKey: candidate) != nil {
                changed = true
            }
        }
        if changed {
            UserDefaults.standard.set(
                dict, forKey: "pageCacheCooldown")
        }
    }

    /// 缓存键迁移候选（196 三源拆分）：旧
    /// triple 的分类/榜单缓存迁到单源键——
    /// module triple→tencent/iqiyi/youku，
    /// 分类 iqiyi:rank↔rank、cat↔rank 互认。
    /// 只读迁移不删旧键，triple 共存仍可用
    static func migratedKeys(for key: String) -> [String] {
        var out = [key]
        let parts = key.split(
            separator: "|", maxSplits: 2,
            omittingEmptySubsequences: false)
            .map(String.init)
        guard parts.count == 3 else { return out }
        let moduleId = parts[0]
        let kind = parts[1]
        let name = parts[2]
        guard ["tencent", "iqiyi", "youku"]
            .contains(moduleId),
              kind == "cat" || kind == "rank"
        else { return out }
        var names = [name]
        if name.hasPrefix(moduleId + ":") {
            names.append(String(
                name.dropFirst(moduleId.count + 1)))
        } else {
            names.append(moduleId + ":" + name)
        }
        let isRankName = ["rank", moduleId + ":rank",
                          "风云榜"].contains(name)
        if isRankName {
            names += ["rank", moduleId + ":rank",
                      "风云榜"]
        }
        for legacyModule in [moduleId, "triple"] {
            for legacyKind in isRankName
                ? [kind, kind == "cat" ? "rank" : "cat"]
                : [kind] {
                for legacyName in names {
                    let candidate = legacyModule + "|"
                        + legacyKind + "|" + legacyName
                    if !out.contains(candidate) {
                        out.append(candidate)
                    }
                }
            }
        }
        return out
    }
    /// 落盘旧榜兜底（192 榜单页/195 首页分类）：
    /// 第一页成功即落盘最小字段，冷启动/源冷却
    /// 回空时读旧榜上屏不空白；7 天过期，源更新
    /// invalidate 同步清。只认 rank/cat 两类键，
    /// 搜索/详情不落盘防膨胀
    static func staleList(key: String) -> ListEntry? {
        for candidate in migratedKeys(for: key) {
            if let entry = decodeStaleList(key: candidate) {
                if candidate != key,
                   let data = UserDefaults.standard.data(
                       forKey: "pageCacheStale|" + candidate) {
                    // 迁到新键落盘，下次直读；旧键保留
                    UserDefaults.standard.set(
                        data,
                        forKey: "pageCacheStale|" + key)
                    DiaryStore.shared.add(
                        "页面缓存键迁移：" + candidate
                            + " → " + key)
                }
                return entry
            }
        }
        return nil
    }

    private static func decodeStaleList(
        key: String
    ) -> ListEntry? {
        guard key.contains("|rank|")
                || key.contains("|cat|"),
              let data = UserDefaults.standard.data(
                  forKey: "pageCacheStale|" + key),
              let dict = (try? JSONSerialization
                  .jsonObject(with: data))
                  as? [String: Any],
              let saved = dict["savedAt"] as? Double,
              Date().timeIntervalSince1970 - saved
                  < 7 * 24 * 3600,
              let raw = dict["items"] as? [[String: Any]]
        else { return nil }
        let items = raw.map { row -> DramaItem in
            var item = DramaItem()
            item.id = JSON.dictString(row["id"])
            item.source = JSON.dictString(row["source"])
            item.sourceId = JSON.dictString(row["sourceId"])
            item.platform = JSON.dictString(row["platform"])
            item.title = JSON.dictString(row["title"])
            item.desc = JSON.dictString(row["desc"])
            item.coverURL = JSON.dictString(row["coverURL"])
            item.backdropURL = JSON.dictString(
                row["backdropURL"])
            item.totalEpisodes = JSON.dictInt(
                row["totalEpisodes"])
            item.actors = JSON.dictStringArray(row["actors"])
            item.year = JSON.dictString(row["year"])
            item.typeName = JSON.dictString(row["typeName"])
            item.durationText = JSON.dictString(
                row["durationText"])
            item.ratingText = JSON.dictString(
                row["ratingText"])
            item.tags = JSON.dictStringArray(row["tags"])
            return item
        }.filter { !$0.title.isEmpty }
        guard !items.isEmpty else { return nil }
        return ListEntry(
            items: items,
            hasMore: JSON.dictBool(dict["hasMore"]),
            savedAt: Date(timeIntervalSince1970: saved),
            page: max(1, JSON.dictInt(dict["page"])))
    }

    private static func persistStaleList(
        key: String, items: [DramaItem], hasMore: Bool,
        page: Int = 1
    ) {
        let isRanking = key.contains("|rank|")
        guard isRanking || key.contains("|cat|")
        else { return }
        // 分类键多（每源多分类）：只存 30 条够
        // 首屏兜底，榜单存 60 条保名次完整
        let rows: [[String: Any]] = items
            .prefix(isRanking ? 60 : 30).map {
            [
                "id": $0.id, "source": $0.source,
                "sourceId": $0.sourceId,
                "platform": $0.platform,
                "title": $0.title, "desc": $0.desc,
                "coverURL": $0.coverURL,
                "backdropURL": $0.backdropURL,
                "totalEpisodes": $0.totalEpisodes,
                "actors": $0.actors, "year": $0.year,
                "typeName": $0.typeName,
                "durationText": $0.durationText,
                "ratingText": $0.ratingText,
                "tags": $0.tags,
            ]
        }
        let dict: [String: Any] = [
            "savedAt": Date().timeIntervalSince1970,
            "hasMore": hasMore, "items": rows,
            "page": max(1, page),
        ]
        if let data = try? JSONSerialization.data(
            withJSONObject: dict) {
            UserDefaults.standard.set(
                data, forKey: "pageCacheStale|" + key)
        }
        // 落盘键封顶（195 分类键加入后防膨胀）：
        // 超 72 键删最旧，当前键刚写必最新不误删
        let staleKeys = UserDefaults.standard
            .dictionaryRepresentation().keys
            .filter { $0.hasPrefix("pageCacheStale|") }
        if staleKeys.count > 72 {
            var dated: [(String, Double)] = []
            for staleKey in staleKeys {
                var saved = 0.0
                if let data = UserDefaults.standard
                    .data(forKey: staleKey),
                   let dict = (try? JSONSerialization
                       .jsonObject(with: data))
                       as? [String: Any],
                   let value = dict["savedAt"] as? Double {
                    saved = value
                }
                dated.append((staleKey, saved))
            }
            dated.sort { $0.1 < $1.1 }
            for (oldKey, _) in dated.prefix(
                staleKeys.count - 72) {
                UserDefaults.standard
                    .removeObject(forKey: oldKey)
            }
        }
    }

    static func storeList(
        key: String, items: [DramaItem], hasMore: Bool,
        page: Int = 1
    ) {
        guard !items.isEmpty else { return }
        persistStaleList(
            key: key, items: items, hasMore: hasMore,
            page: page)
        lists[key] = ListEntry(
            items: items, hasMore: hasMore,
            savedAt: Date(), page: max(1, page)
        )
        if lists.count > 80 {
            for old in lists.sorted(by: { $0.value.savedAt < $1.value.savedAt }).prefix(20) {
                lists.removeValue(forKey: old.key)
            }
        }
    }
    static func detail(key: String) -> DetailEntry? {
        guard let entry = details[key],
              Date().timeIntervalSince(entry.savedAt) < ttl
        else { return nil }
        return entry
    }
    static func storeDetail(key: String, drama: DramaItem, chapters: [ChapterItem]) {
        guard !chapters.isEmpty else { return }
        details[key] = DetailEntry(drama: drama, chapters: chapters, savedAt: Date())
        if details.count > 60 {
            for old in details.sorted(by: { $0.value.savedAt < $1.value.savedAt }).prefix(15) {
                details.removeValue(forKey: old.key)
            }
        }
    }
    static func suggestionWords(key: String) -> [String]? {
        guard let entry = suggestions[key],
              Date().timeIntervalSince(entry.savedAt) < ttl
        else { return nil }
        return entry.words
    }
    static func storeSuggestions(key: String, words: [String]) {
        guard !words.isEmpty else { return }
        suggestions[key] = (words, Date())
        if suggestions.count > 80 {
            for old in suggestions.sorted(by: { $0.value.savedAt < $1.value.savedAt }).prefix(20) {
                suggestions.removeValue(forKey: old.key)
            }
        }
    }
}

// build265 cattv align retrigger

/// 豆瓣热门推荐（build267）：拉豆瓣电影/剧集
/// 热门榜（title/rate），规范化标题→评分表供
/// 首页排序与徽章；只排序源内已有条目、未匹
/// 配绝不展示。UserDefaults 缓存 6 小时，带
/// 浏览器 UA、超时 5 秒、失败静默（回 nil，
/// 调用方退化源内 score 排序）
enum DoubanRecommend {
    private static let ratesKey = "doubanRecommendRates.v1"
    private static let savedAtKey =
        "doubanRecommendRatesSavedAt.v1"
    private static let ttl: TimeInterval = 6 * 3600

    /// 6 小时内缓存（冷启动种子同步读）
    static func freshCachedRates() -> [String: Double]? {
        let savedAt = UserDefaults.standard.double(
            forKey: savedAtKey)
        guard savedAt > 0,
              Date().timeIntervalSince1970 - savedAt < ttl
        else { return nil }
        return cachedRates()
    }

    private static func cachedRates() -> [String: Double]? {
        guard let dict = UserDefaults.standard.dictionary(
            forKey: ratesKey), !dict.isEmpty
        else { return nil }
        var rates: [String: Double] = [:]
        for (key, value) in dict {
            if let number = value as? NSNumber,
               number.doubleValue > 0 {
                rates[key] = number.doubleValue
            }
        }
        return rates.isEmpty ? nil : rates
    }

    /// 取豆瓣表：缓存新鲜直回；过期并行拉电影+
    /// 剧集热门各 30 条合并（同名取高分）；任一
    /// 路成功即用并回写缓存，两路全失败回过期
    /// 缓存兜底、无缓存回 nil 静默
    static func loadRates() async -> [String: Double]? {
        if let fresh = freshCachedRates() { return fresh }
        async let movie = fetch(type: "movie")
        async let tv = fetch(type: "tv")
        let merged = await (movie, tv)
        var rates: [String: Double] = [:]
        for part in [merged.0, merged.1] {
            for (key, rate) in part ?? [:] {
                rates[key] = max(rates[key] ?? 0, rate)
            }
        }
        guard !rates.isEmpty else { return cachedRates() }
        UserDefaults.standard.set(rates, forKey: ratesKey)
        UserDefaults.standard.set(
            Date().timeIntervalSince1970,
            forKey: savedAtKey)
        return rates
    }

    private static func fetch(
        type: String
    ) async -> [String: Double]? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "movie.douban.com"
        components.path = "/j/search_subjects"
        components.queryItems = [
            URLQueryItem(name: "type", value: type),
            URLQueryItem(name: "tag", value: "热门"),
            URLQueryItem(name: "sort", value: "recommend"),
            URLQueryItem(name: "page_limit", value: "30"),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(
            url: url, timeoutInterval: 5)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 "
                + "like Mac OS X) AppleWebKit/605.1.15 "
                + "(KHTML, like Gecko) Version/26.0 "
                + "Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent")
        request.setValue(
            "https://movie.douban.com/",
            forHTTPHeaderField: "Referer")
        guard let (data, response) = try? await URLSession
            .shared.data(for: request),
              (response as? HTTPURLResponse)?
                .statusCode == 200,
              let root = (try? JSONSerialization
                .jsonObject(with: data))
                as? [String: Any],
              let subjects = root["subjects"]
                as? [[String: Any]]
        else { return nil }
        var rates: [String: Double] = [:]
        for subject in subjects {
            guard let title = subject["title"] as? String,
                  let rateText = subject["rate"] as? String,
                  let rate = Double(rateText), rate > 0
            else { continue }
            let key = SharedLibrary.normalizeTitle(title)
            guard !key.isEmpty else { continue }
            rates[key] = max(rates[key] ?? 0, rate)
        }
        return rates.isEmpty ? nil : rates
    }
}

/// 海报主色（build267）：小图缩 8×8 取平均色
/// 作首页背景渐变主色，失败回 nil 退化默认
enum PosterTint {
    static func averageColor(_ image: UIImage) -> Color? {
        guard let cgImage = image.cgImage else { return nil }
        let side = 8
        var pixels = [UInt8](
            repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels,
            width: side, height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo
                .premultipliedLast.rawValue)
        else { return nil }
        context.draw(
            cgImage,
            in: CGRect(x: 0, y: 0, width: side, height: side))
        var red = 0.0
        var green = 0.0
        var blue = 0.0
        var count = 0.0
        for index in stride(
            from: 0, to: pixels.count, by: 4) {
            // 全透明像素不计（预乘后为黑，会拉暗）
            guard pixels[index + 3] > 16 else { continue }
            red += Double(pixels[index])
            green += Double(pixels[index + 1])
            blue += Double(pixels[index + 2])
            count += 1
        }
        guard count > 0 else { return nil }
        return Color(
            red: red / count / 255,
            green: green / count / 255,
            blue: blue / count / 255)
    }
}
