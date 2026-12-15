import SwiftUI

/// 混排取页的单成分结果（2.2.14）：并发拉多个成分
/// 分类时逐个收成败，单个成分失败不拖垮整轮
private enum MixedPageResult {
    case success(DramaPage)
    case failure(Error)
}

/// 源类（2.3.1）：分段控件随历史页切换删除，枚举保留
/// 给首页跟随逻辑用——首页与历史页、收藏页都按它走
/// 资源页「设为当前」的统一当前
enum SourceKind: String {
    case station = "站源"
    case file = "文件源"
}

/// 首页：站源模式接当前模块的真实数据（分类 + 列表），
/// 文件源模式列出已配置的文件源（与资源页同一份数据），
/// 点开进浏览页 / HTTP 直链直接播（对齐 Flutter 版信息架构）。
struct HomeView: View {
    @EnvironmentObject private var store: ModuleStore
    @EnvironmentObject private var fileStore: FileSourceStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var blurState: CoverBlurState
    /// 首页跟随的源类（修复轮 29 追加，用户定）：不再
    /// 是首页本地状态——跟随资源页「设为当前」的统一
    /// 当前（最后设的那类赢，存在设置里）；首页分段
    /// 切换也写回同一处，两边始终一致
    private var sourceKind: SourceKind {
        settings.homeFollowKind == "file" ? .file : .station
    }

    /// 首页页头呈现的当前源名字（修复轮 29 追加）
    private var currentSourceName: String {
        sourceKind == .station
            ? (store.currentModule?.name ?? "站源")
            : (fileStore.currentSource?.name ?? "文件源")
    }

    @State private var categories: [CatalogCategory] = []
    @State private var selectedCategory = ""

    /// 首页四态键：驱动骨架/空/内容 opacity 过渡
    private var homeContentState: String {
        if store.currentModule == nil { return "none" }
        if loading && items.isEmpty { return "loading" }
        if items.isEmpty && errorText == nil && !loading {
            return "empty"
        }
        return "content"
    }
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
    /// 混排状态（2.2.14，用户定）：合成「推荐」分类
    /// 选中时，各成分分类各自的下一页页码与 hasMore
    /// 分开记——成分进度不一致（某成分失败跳过、页
    /// 码落后）时不互相拖累；第一页混排分支每次重置
    @State private var mixedNextPages: [String: Int] = [:]
    @State private var mixedHasMore: [String: Bool] = [:]
    @State private var loading = false
    @State private var loadingMore = false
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
    /// 冷启动首帧闸（首条无感播放）：推荐流首条撤
    /// 盖前，分类/第一页并行刷新与全量封面预取推
    /// 迟（封面只预取前 6 条），带宽与 JS 池只供
    /// 首条起播；撤盖回调置位后放行。切源重置
    @State private var feedFirstFrameLifted = false

    /// 首页冷启动路径的模块调用超时（修复轮 17）：20 秒。
    /// 全局 60 秒守门（ModuleRuntimePool）不动，只缩
    /// 首页的 categories + 第一页 catalogPage 两路——
    /// 冷启动慢模块不再让首页长时间转圈
    private static let homeCallTimeout: TimeInterval = 20

    /// 混排合成分类的固定 id（2.2.14）：不是模块的真
    /// 实分类，只作首页内部的选中标记与推荐流池键；
    /// 选中它时第一页/加载更多走混排分支，其余分类
    /// 走原有单分类路径
    private static let mixedCategoryId = "__mixed_recommend__"

    var body: some View {
        // 当前 provider 只取一次：currentProvider() 要
        // 扫模块表，旧版 body 里 showsFeed 分支与网格
        // 分支各取一遍、每次重算都付
        let provider = store.currentProvider()
        return NavigationStack {
            Group {
                // 推荐流真全屏沉浸（修复轮 18）：流独占
                // 整屏（含安全区），页头三件套改悬浮胶囊
                // 组叠在画面顶部、不占布局高度；切回网格
                // /文件源时恢复原来的页头在流内布局
                if showsFeed, let provider {
                    ZStack(alignment: .top) {
                        StationFeedView(
                            provider: provider,
                            categoryId: selectedCategory,
                            initialItems: items,
                            initialPage: page,
                            initialHasMore: hasMore,
                            navSuspended: navSuspended,
                            onFirstFrameLifted: {
                                feedFirstFrameLifted = true
                                // 闸放行后补全量封面预取
                                prefetchCovers()
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        floatingHeader(provider: provider)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 10) {
                            headerRow(provider: provider)
                            // 「站源/文件源」分段已删（修复轮
                            // 32，用户点名）：与资源页「设为
                            // 当前」重复——首页只跟随资源页
                            // 的决定，不再自带切换开关（切
                            // 到网格源时它冒出来、流源时又
                            // 不在，正是用户说的「切换其他
                            // 源会自动出现」）
                        }
                        .padding()
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                if sourceKind == .station {
                                    stationContent(provider: provider)
                                } else {
                                    fileContent
                                }
                            }
                            .padding()
                            .animation(
                                GlassAnim.fade, value: homeContentState
                            )
                        }
                    }
                }
            }
            .animation(.easeInOut(duration: 0.2), value: sourceKind)
            .onAppear {
                navSuspended = false
                // 持续刮削回查（修复轮 29）：每次打开
                // App 进首页时，把刮过的文件夹回查一
                // 遍，有新文件自动后台重刮（进程内只
                // 查一轮，细节见 LibraryStore）
                library.kickContinuousScrape(
                    sources: fileStore.sources,
                    tmdbKeys: settings.effectiveTmdbKeys
                )
            }
            // 紧凑自定义头（修复轮 15，UI-1）：系统大标题栏
            // 约 120pt、内容自屏幕约 21% 处才开始；隐藏
            // 系统标题栏、自绘一行「标题 + 搜索」与分段
            // 控件同屏，内容起点上移到安全区下沿。其余
            // 四个 Tab 根页改 .inline 小标题统一口径
            .toolbar(.hidden, for: .navigationBar)
            .task(id: store.currentSourceId) {
                // 切到哪个模块就按哪个模块的「首页展示」
                // 设置呈现（修复轮 29 追加/补修）
                applyStationMode()
                await reloadFromModule()
            }
            // 资源页改了当前模块的展示设置，首页立即跟随
            .onChange(of: settings.moduleHomeModes) { _, _ in
                applyStationMode()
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
                    items = []
                    itemsModuleId = newId
                    categories = []
                    selectedCategory = ""
                    page = 1
                    hasMore = false
                }
            }
            .onChange(of: settings.homeFollowKind) { _, newKind in
                DiaryStore.shared.add(
                    "首页跟随：源类变为 \(newKind == "file" ? "文件源" : "站源")"
                        + "，当前文件源「\(fileStore.currentSource?.name ?? "无")」"
                )
            }
            .onChange(of: fileStore.currentSourceId) { _, _ in
                DiaryStore.shared.add(
                    "首页跟随：当前文件源变为「\(fileStore.currentSource?.name ?? "无")」"
                )
            }
        }
    }

    /// 推荐流可展示条件：站源模式 + 流模式 + 有模块
    /// 且已有条目（缓存秒显或刷新到货）；否则回落到
    /// ScrollView 分支展示加载/空/错误态与网格
    private var showsFeed: Bool {
        sourceKind == .station && stationMode == .feed
            && store.currentModule != nil && !items.isEmpty
            && itemsModuleId == store.currentSourceId
    }

    /// 首页展示方式应用（修复轮 29 补修）：推荐流/网
    /// 格只由资源页该源下方的设置决定，页头切换钮已
    /// 撤；切模块时与设置变更时都经这里重应用
    private func applyStationMode() {
        stationMode = settings.moduleHomeMode(store.currentSourceId)
            == "grid" ? .grid : .feed
    }

    /// 悬浮页头（修复轮 18 首版为散落的胶囊组；修复
    /// 轮 19 收成一个容器；修复轮 21 再拆开，条目 1/2）：
    /// 2.0.4 真机反馈——整块容器还是太大、压人物额头，
    /// 用户定：删掉「首页」标题行，其余上移，并拆成
    /// 一个个独立小胶囊（分段一个、推荐流一个、网格
    /// 一个、搜索一个），不要一整块玻璃容器。现为单
    /// 行：分段（compact 收紧内边距）+ 模式切换 + 眼睛
    /// /搜索，各自带玻璃、互不相连；轮 20 测得单行放
    /// 不下是旧尺寸（分段横向内边距 18、切换钮 10），
    /// compact 后总宽收进屏宽。各胶囊透明度保持各自
    /// 原观感：分段/切换钮原本就是 .regular 胶囊贴在
    /// 容器上、沿用 .regular；眼睛/搜索原本直接落在
    /// .clear 容器上、现落 .clear 玻璃圆钮
    private func floatingHeader(provider: ModuleProvider?) -> some View {
        HStack(spacing: 8) {
            // 当前源名字胶囊（修复轮 29 追加；补修再调）：
            // 与右侧按钮同高（36）、同字号口径，不再是
            // 一颗小一号的胶囊；推荐流/网格切换已撤出
            // 页头（与资源页该源下方的「首页展示」设置
            // 重复，用户定只留资源页一处）
            Text(currentSourceName)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .glassEffect(.clear.interactive(), in: Capsule())
            Spacer()
            if sourceKind == .station {
                stationHeaderActions(floating: true, provider: provider)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    /// 站源侧页头按钮（封面模糊眼睛 + 搜索）：悬浮
    /// 页头与流内页头共用。floating 决定外观——修复
    /// 轮 21 前悬浮时图标直接落整块容器玻璃上，容器
    /// 拆掉后各钮自带玻璃圆底：悬浮用 .clear（它们原
    /// 本就落在 .clear 容器上，透明度保持），36×36；
    /// 流内保持原 .regular 玻璃圆钮 38×38
    private func stationHeaderActions(
        floating: Bool, provider: ModuleProvider?
    ) -> some View {
        HStack(spacing: 8) {
            // 封面模糊眼睛按钮（外观设置开启「封面模糊
            // 按钮」才出现）：切换会话模糊模式 全部 ↔ 关闭
            if appearance.blurCoversButton {
                Button {
                    blurState.toggle()
                } label: {
                    if floating {
                        Image(systemName: blurState.mode == "off"
                            ? "eye.slash" : "eye")
                            .frame(width: 36, height: 36)
                            .glassEffect(.clear.interactive(), in: Circle())
                            .contentShape(Circle())
                    } else {
                        Image(systemName: blurState.mode == "off"
                            ? "eye.slash" : "eye")
                            .frame(width: 38, height: 38)
                            .glassEffect(.regular.interactive(), in: Circle())
                    }
                }
                .buttonStyle(.plain)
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
                    if floating {
                        Image(systemName: "chart.bar")
                            .frame(width: 36, height: 36)
                            .glassEffect(.clear.interactive(), in: Circle())
                            .contentShape(Circle())
                    } else {
                        Image(systemName: "chart.bar")
                            .frame(width: 38, height: 38)
                            .glassEffect(.regular.interactive(), in: Circle())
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
            NavigationLink {
                SearchView()
            } label: {
                if floating {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 36, height: 36)
                        .glassEffect(.clear.interactive(), in: Circle())
                        .contentShape(Circle())
                } else {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 38, height: 38)
                        .glassEffect(.regular.interactive(), in: Circle())
                }
            }
            .buttonStyle(.plain)
            // 推入搜索页 = 离开推荐流（修复轮 18）：
            // 点按同时置导航挂起，流暂停；返回时
            // HomeView.onAppear 复位恢复
            .simultaneousGesture(
                TapGesture().onEnded { navSuspended = true }
            )
        }
    }

    /// 自定义页头（流内版，网格/文件源模式）：只剩
    /// 站源侧按钮一行（搜索/眼睛靠右）。悬浮版已由
    /// floatingHeader 独立承载（修复轮 19），不再走
    /// 这里。「首页」标题行删除（修复轮 21，条目 1）：
    /// 与悬浮页头同口径——底部 Tab 已标「首页」，页
    /// 头标题纯占高，删后其余控件整体上移
    private func headerRow(provider: ModuleProvider?) -> some View {
        HStack(spacing: 8) {
            // 当前源名字（修复轮 29 追加）：跟随资源页
            // 设的当前源；搜索按钮保留原位（右侧不动）
            Text(currentSourceName)
                .font(.headline)
                .lineLimit(1)
            Spacer()
            if sourceKind == .station {
                stationHeaderActions(floating: false, provider: provider)
            }
        }
    }

    // MARK: - 站源模式

    @ViewBuilder
    private func stationContent(provider: ModuleProvider?) -> some View {
        if store.currentModule == nil {
            // 空状态统一到 ContentUnavailableView（修复轮 15，UI-2）
            ContentUnavailableView(
                "还没有可用的站源模块",
                systemImage: "puzzlepiece.extension",
                description: Text(store.providerError() ?? "去「资源」页从 URL 安装一个模块，或先装内置示例模块验证链路。")
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            if !categories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    // 分类多时懒加载横排，只建可见胶囊
                    LazyHStack(spacing: 8) {
                        ForEach(categories) { category in
                            Button {
                                guard selectedCategory != category.id else { return }
                                withAnimation(GlassAnim.select) {
                                    selectedCategory = category.id
                                }
                                Task { await loadFirstPage() }
                            } label: {
                                Text(category.name)
                                    .font(.subheadline.weight(
                                        selectedCategory == category.id ? .semibold : .regular
                                    ))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(
                                selectedCategory == category.id
                                    ? .regular.tint(.white.opacity(0.35))
                                    : .regular,
                                in: Capsule()
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if let errorText {
                VStack(alignment: .leading, spacing: 8) {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Button("重试") { Task { await reloadFromModule() } }
                        .font(.footnote)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .glassEffect(.regular.tint(.red.opacity(0.08)), in: RoundedRectangle(cornerRadius: 16))
            }

            if loading && items.isEmpty {
                // 骨架占位（修复轮 17）：无缓存冷启动时
                // 显示格子骨架，不再整屏只有一个转圈
                HomeSkeletonGrid()
                    .transition(.opacity)
            } else if items.isEmpty && errorText == nil && !loading {
                ContentUnavailableView(
                    "这个分类暂时没有内容",
                    systemImage: "film.stack",
                    description: Text("换个分类看看。")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .transition(.opacity)
            } else if let provider {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 104), spacing: 12)],
                    spacing: 14
                ) {
                    // 带下标枚举：分页提前量判定直接用下标，
                    // 旧版每格出现都 firstIndex 全表扫描，
                    // 多页条目下是 O(n²)
                    ForEach(
                        Array(items.enumerated()), id: \.element.id
                    ) { index, item in
                        NavigationLink {
                            DramaDetailView(provider: provider, item: item)
                        } label: {
                            DramaCell(
                                item: item, moduleId: provider.manifest.id
                            )
                        }
                        .buttonStyle(.plain)
                        // 分页提前量（修复轮 15，F4）：滚到
                        // 距尾部约两行时就预拉下一页，不等
                        // 滚到底再点「加载更多」
                        .onAppear {
                            lastVisibleIndex = max(
                                lastVisibleIndex, index
                            )
                            if hasMore, !loadingMore,
                               index >= items.count - 6 {
                                Task { await loadNextPage() }
                            }
                        }
                    }
                }
                if hasMore {
                    Button {
                        Task { await loadNextPage() }
                    } label: {
                        if loadingMore {
                            ProgressView()
                        } else {
                            Text("加载更多")
                                .font(.subheadline)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: Capsule())
                }
            }
        }
    }

    @ViewBuilder
    private var fileContent: some View {
        if fileStore.sources.isEmpty {
            ContentUnavailableView(
                "还没有文件源",
                systemImage: "folder.badge.plus",
                description: Text("去「资源」页添加 WebDAV / FTP / HTTP 直链，或天翼 / 移动云盘。")
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else if let current = fileStore.currentSource {
            // 首页跟随当前文件源（修复轮 29 追加）：只呈
            // 这一个源；呈现方式按资源页该源下方的设置
            // ——片库网格（刮削海报墙）或文件列表（打开
            // 浏览）。其余源在资源页里
            VStack(alignment: .leading, spacing: 20) {
                if settings.fileHomeMode(current.id) == "grid" {
                    let libShows = library.shows(forSource: current.id)
                    if !libShows.isEmpty {
                        LibrarySectionView(source: current, shows: libShows)
                    } else {
                        // 空片库引导（修复轮 32）：把刮削入
                        // 口说到明处——点下方卡片进文件浏览，
                        // 长按一个文件夹选「刮削片库」（或
                        // 工具栏魔杖），刮完这里就是海报墙；
                        // 刮过的文件夹之后每次打开自动回查
                        Text("这个源还没有片库。点下方卡片进文件浏览，长按一个文件夹选「刮削片库」，刮完这里就是海报墙。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                NavigationLink {
                    FileSourceOpenView(source: current)
                } label: {
                    FileSourceRow(source: current, isCurrent: true)
                        .padding(14)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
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
            categories = cached.categories
            selectedCategory = cached.selectedCategory
            items = Self.deduped(cached.items)
            itemsModuleId = provider.manifest.id
            page = 1
            hasMore = cached.hasMore
            restoredFromCache = true
            prefetchCovers()
            // 缓存是否早于混排（2.2.14 补修）：缓存分
            // 类表里还没有合成项 = 老版本存的，那时没
            // 有「推荐」可选、默认选中就是第一个真实
            // 分类；新版本存的缓存里用户选什么就是什
            // 么，哪怕选的恰是第一个真实分类也不许替
            // 他改回「推荐」
            let cachePredatesMixed = !cached.categories.contains {
                $0.id == Self.mixedCategoryId
            }
            applyMixedCategoryIfNeeded()
            // 缓存选中迁移（2.2.14）：仅对老版本缓存——
            // 默认选中就是第一个真实分类（旧默认行
            // 为），升级后改选合成「推荐」；合成项不在
            // 表里（混排未启用）或用户在缓存里选的是
            // 别的分类时，尊重原选中不动
            if cachePredatesMixed,
               selectedCategory != Self.mixedCategoryId,
               categories.contains(where: { $0.id == Self.mixedCategoryId }),
               let firstReal = categories.first(
                   where: { $0.id != Self.mixedCategoryId }
               ),
               selectedCategory == firstReal.id {
                selectedCategory = Self.mixedCategoryId
            }
        } else {
            categories = []
            items = []
            selectedCategory = ""
            page = 1
            hasMore = false
        }
        loading = !restoredFromCache
        defer { loading = false }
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
            categories = try await provider.categories(
                timeout: Self.homeCallTimeout
            )
            applyMixedCategoryIfNeeded()
            selectedCategory = categories.first?.id ?? ""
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
        do {
            let fresh = try await provider.categories(
                timeout: Self.homeCallTimeout
            )
            if !fresh.isEmpty {
                categories = fresh
                applyMixedCategoryIfNeeded()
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

    /// 混排成分识别（2.2.14）：分类名含「漫剧」/「真
    /// 人」/「AI」（大小写不敏感）各算一个成分，同种
    /// 只取分类表里先出现的一个；返回顺序 = 分类表
    /// 出现顺序。合成项本身不算成分
    private func mixedComponents() -> [CatalogCategory] {
        var components: [CatalogCategory] = []
        var seenKinds = Set<String>()
        for category in categories
        where category.id != Self.mixedCategoryId {
            let kind: String?
            if category.name.contains("漫剧") {
                kind = "漫剧"
            } else if category.name.contains("真人") {
                kind = "真人"
            } else if category.name.range(
                of: "ai", options: .caseInsensitive
            ) != nil {
                kind = "AI"
            } else {
                kind = nil
            }
            guard let matchedKind = kind,
                  !seenKinds.contains(matchedKind) else { continue }
            seenKinds.insert(matchedKind)
            components.append(category)
        }
        return components
    }

    /// 合成「推荐」分类维护（2.2.14）：成分 ≥2 个才启
    /// 用混排——合成项插到分类表最前面；已在表里就
    /// 不重复插（新版本缓存里已存）。成分不足时把残
    /// 留的合成项摘掉（模块分类变了的兜底），当前选
    /// 中正落在合成项上则回落第一个真实分类
    private func applyMixedCategoryIfNeeded() {
        let hasSynthetic = categories.contains {
            $0.id == Self.mixedCategoryId
        }
        // 模块自带推荐分类（红果 4.0.4「推荐流」带
        // recommendable/recommendId；缓存分类丢标记，
        // 名字前缀兜底）：宿主不再自加合成「推荐」，
        // 免首页两个推荐；残留合成项摘掉，选中在合成
        // 项上则迁到模块推荐分类
        if let moduleRecommend = categories.first(where: {
            $0.id != Self.mixedCategoryId
                && ($0.recommendable
                    || $0.name.trimmingCharacters(
                        in: .whitespaces
                    ).hasPrefix("推荐"))
        }) {
            if hasSynthetic {
                categories.removeAll {
                    $0.id == Self.mixedCategoryId
                }
                if selectedCategory == Self.mixedCategoryId {
                    selectedCategory = moduleRecommend.id
                }
            }
            return
        }
        if mixedComponents().count >= 2 {
            if !hasSynthetic {
                categories.insert(
                    CatalogCategory(
                        id: Self.mixedCategoryId, name: "推荐"
                    ),
                    at: 0
                )
            }
        } else if hasSynthetic {
            categories.removeAll { $0.id == Self.mixedCategoryId }
            if selectedCategory == Self.mixedCategoryId {
                selectedCategory = categories.first?.id ?? ""
            }
        }
    }

    /// 多页条目 1:1:1 轮流交错合并（2.2.14 混排）：
    /// 按入参顺序（= 成分顺序）轮着取条，某页先取空
    /// 就跳过它、其余继续；去重由调用方过 deduped
    private static func interleaved(
        _ pages: [[DramaItem]]
    ) -> [DramaItem] {
        var merged: [DramaItem] = []
        merged.reserveCapacity(pages.reduce(0) { $0 + $1.count })
        var index = 0
        while true {
            var appended = false
            for pageItems in pages {
                if index < pageItems.count {
                    merged.append(pageItems[index])
                    appended = true
                }
            }
            if !appended { break }
            index += 1
        }
        return merged
    }

    /// 混排并发取页（2.2.14）：给定的 (成分, 页码)
    /// 一起并发拉，逐个收结果——单个成分失败不拖垮
    /// 整轮，成败按成分顺序分开返回给调用方处理。
    /// 取消口径：任一成分抛取消错误且当前任务已取
    /// 消时，整体抛 CancellationError 给外层 catch，
    /// 不把取消记成成分失败
    private func fetchMixedPages(
        provider: ModuleProvider,
        requests: [(CatalogCategory, Int)],
        timeout: TimeInterval?
    ) async throws -> [(CatalogCategory, MixedPageResult)] {
        let collected = await withTaskGroup(
            of: (String, MixedPageResult).self
        ) { group in
            for request in requests {
                group.addTask {
                    do {
                        let fetched = try await provider.catalogPage(
                            page: request.1,
                            category: request.0.id,
                            timeout: timeout
                        )
                        return (request.0.id, .success(fetched))
                    } catch {
                        return (request.0.id, .failure(error))
                    }
                }
            }
            var results: [(String, MixedPageResult)] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
        if Task.isCancelled {
            for (_, result) in collected {
                if case .failure(let error) = result,
                   Self.isCancellation(error) {
                    throw CancellationError()
                }
            }
        }
        let byId = Dictionary(
            collected.map { ($0.0, $0.1) },
            uniquingKeysWith: { first, _ in first }
        )
        return requests.compactMap { request in
            guard let result = byId[request.0.id] else { return nil }
            return (request.0, result)
        }
    }

    @MainActor
    private func loadFirstPage(keepItemsOnFailure: Bool = false) async {
        guard let provider = store.currentProvider(), !selectedCategory.isEmpty else { return }
        firstPageGeneration += 1
        let generation = firstPageGeneration
        let category = selectedCategory
        loading = true
        errorText = nil
        defer { if generation == firstPageGeneration { loading = false } }
        if category == Self.mixedCategoryId {
            await loadFirstMixedPage(
                provider: provider,
                keepItemsOnFailure: keepItemsOnFailure,
                generation: generation
            )
            return
        }
        do {
            let result = try await provider.catalogPage(
                page: 1, category: category,
                timeout: Self.homeCallTimeout
            )
            // 已被更新的第一页请求取代：旧响应直接丢弃，
            // 不覆盖新分类条目/选中态
            guard generation == firstPageGeneration else { return }
            items = Self.deduped(result.items)
            itemsModuleId = provider.manifest.id
            page = 1
            hasMore = result.hasMore
            prefetchCovers()
            // 首页载荷落盘（修复轮 17）：下次冷启动秒显
            HomeCatalogCache.save(
                moduleId: provider.manifest.id,
                payload: HomeCatalogCache.Payload(
                    categories: categories,
                    selectedCategory: selectedCategory,
                    items: result.items,
                    hasMore: result.hasMore
                )
            )
            if !result.warning.isEmpty {
                errorText = result.warning
            }
        } catch {
            guard generation == firstPageGeneration else { return }
            if Self.isCancellation(error) {
                // 取消不是失败（2.2.13，缺陷 5）：被取
                // 消的刷新不许清条目、不许记失败行
                DiaryStore.shared.add(
                    "首页第一页刷新被取消（页面切换/新刷新取代），保留现有内容，不记失败"
                )
            } else if keepItemsOnFailure, !items.isEmpty {
                // 后台刷新失败：保留已显示的缓存内容
                DiaryStore.shared.add(
                    "首页第一页刷新失败，保留缓存内容：\(error.localizedDescription)"
                )
            } else {
                errorText = error.localizedDescription
                items = []
                hasMore = false
            }
        }
    }

    /// 首页第一页·混排分支（2.2.14）：各成分第 1 页
    /// 并发拉、按成分顺序交错合并。成分失败跳过并记
    /// 日记（页码不前进、下轮重试），其余照常出；全
    /// 部失败才走与单分类第一页相同的失败口径（取
    /// 消/保留缓存/报错清空）。入口先重置混排状态
    @MainActor
    private func loadFirstMixedPage(
        provider: ModuleProvider, keepItemsOnFailure: Bool,
        generation: Int
    ) async {
        let components = mixedComponents()
        mixedNextPages = [:]
        mixedHasMore = [:]
        for component in components {
            mixedNextPages[component.id] = 1
            mixedHasMore[component.id] = true
        }
        guard !components.isEmpty else {
            hasMore = false
            return
        }
        do {
            let results = try await fetchMixedPages(
                provider: provider,
                requests: components.map { ($0, 1) },
                timeout: Self.homeCallTimeout
            )
            guard generation == firstPageGeneration else { return }
            var successPages: [[DramaItem]] = []
            var firstWarning = ""
            var firstError: Error?
            for (category, result) in results {
                switch result {
                case .success(let fetched):
                    successPages.append(fetched.items)
                    mixedNextPages[category.id] = 2
                    mixedHasMore[category.id] = fetched.hasMore
                    if firstWarning.isEmpty {
                        firstWarning = fetched.warning
                    }
                case .failure(let error):
                    if firstError == nil { firstError = error }
                    DiaryStore.shared.add(
                        "混排：分类 \(category.name) 第一页失败，本轮跳过：\(error.localizedDescription)"
                    )
                }
            }
            if successPages.isEmpty {
                // 全部成分失败：把第一个错误抛给下方
                // catch，与单分类第一页同一失败口径
                throw firstError ?? CancellationError()
            }
            let merged = Self.interleaved(successPages)
            items = Self.deduped(merged)
            itemsModuleId = provider.manifest.id
            page = 1
            hasMore = mixedHasMore.values.contains(true)
            prefetchCovers()
            HomeCatalogCache.save(
                moduleId: provider.manifest.id,
                payload: HomeCatalogCache.Payload(
                    categories: categories,
                    selectedCategory: selectedCategory,
                    items: merged,
                    hasMore: hasMore
                )
            )
            if !firstWarning.isEmpty {
                errorText = firstWarning
            }
        } catch {
            guard generation == firstPageGeneration else { return }
            if Self.isCancellation(error) {
                DiaryStore.shared.add(
                    "首页第一页刷新被取消（页面切换/新刷新取代），保留现有内容，不记失败"
                )
            } else if keepItemsOnFailure, !items.isEmpty {
                DiaryStore.shared.add(
                    "首页第一页刷新失败，保留缓存内容：\(error.localizedDescription)"
                )
            } else {
                errorText = error.localizedDescription
                items = []
                hasMore = false
            }
        }
    }

    @MainActor
    private func loadNextPage() async {
        guard let provider = store.currentProvider(), hasMore, !loadingMore else { return }
        if selectedCategory == Self.mixedCategoryId {
            await loadNextMixedPage(provider: provider)
            return
        }
        loadingMore = true
        defer { loadingMore = false }
        let category = selectedCategory
        do {
            let next = page + 1
            let result = try await provider.catalogPage(page: next, category: category)
            // 加载更多期间切了分类：旧页不许拼进新分类
            guard selectedCategory == category,
                  itemsModuleId == provider.manifest.id else { return }
            items = Self.deduped(items + result.items)
            page = next
            hasMore = result.hasMore
            prefetchCovers()
        } catch {
            errorText = error.localizedDescription
        }
    }

    /// 加载更多·混排分支（2.2.14）：仍有下一页的成
    /// 分各拉其下一页（并发），交错合并后追加。成分
    /// 失败跳过并记日记（页码不前进，下轮重试）；全
    /// 部失败把错误写 errorText，与单分类加载更多同
    /// 一口径；取消只记一行日记、不记失败
    @MainActor
    private func loadNextMixedPage(provider: ModuleProvider) async {
        loadingMore = true
        defer { loadingMore = false }
        let pending = mixedComponents().filter {
            mixedHasMore[$0.id] == true
        }
        guard !pending.isEmpty else {
            hasMore = false
            return
        }
        let requests: [(CatalogCategory, Int)] = pending.map {
            ($0, mixedNextPages[$0.id] ?? 1)
        }
        let requestedPages = Dictionary(
            uniqueKeysWithValues: requests.map { ($0.0.id, $0.1) }
        )
        do {
            let results = try await fetchMixedPages(
                provider: provider, requests: requests, timeout: nil
            )
            var successPages: [[DramaItem]] = []
            var firstError: Error?
            var highestPage = page
            for (category, result) in results {
                let requestedPage = requestedPages[category.id] ?? 1
                switch result {
                case .success(let fetched):
                    successPages.append(fetched.items)
                    mixedNextPages[category.id] = requestedPage + 1
                    mixedHasMore[category.id] = fetched.hasMore
                    highestPage = max(highestPage, requestedPage)
                case .failure(let error):
                    if firstError == nil { firstError = error }
                    DiaryStore.shared.add(
                        "混排：分类 \(category.name) 第 \(requestedPage) 页失败，本轮跳过：\(error.localizedDescription)"
                    )
                }
            }
            if successPages.isEmpty {
                // 全部成分失败：抛给下方 catch 写
                // errorText，与单分类加载更多同一口径
                throw firstError ?? CancellationError()
            }
            items = Self.deduped(items + Self.interleaved(successPages))
            page = highestPage
            hasMore = mixedHasMore.values.contains(true)
            prefetchCovers()
        } catch {
            if Self.isCancellation(error) {
                DiaryStore.shared.add(
                    "首页混排加载更多被取消（页面切换/新刷新取代），不记失败"
                )
            } else {
                errorText = error.localizedDescription
            }
        }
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
    private func prefetchCovers() {
        guard !items.isEmpty else { return }
        if page <= 1 { lastVisibleIndex = 0 }
        let start = page <= 1
            ? 0
            : min(lastVisibleIndex, items.count - 1)
        // 冷启动首帧闸：推荐流撤盖前封面只预取前
        // 6 条（首条封面 + 紧邻几条够看），不与首
        // 条视频抢带宽；撤盖回调再补全量窗口
        let window = showsFeed && !feedFirstFrameLifted
            ? 6 : 42
        let end = min(start + window, items.count)
        CoverImageCache.prefetch(
            urls: items[start..<end].compactMap {
                URL(string: $0.coverURL)
            }
        )
    }
}

/// 列表格子：封面 + 标题 + 集数（封面为空时用玻璃占位）
private struct DramaCell: View, Equatable {
    let item: DramaItem
    var moduleId: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 封面框（修复轮 31 改 CoverFrame）：2:3 定
            // 死 + 图层强制裁切；轮 29 补修的 overlay 写
            // 法仍被图片撑出格外、串格误点，本框颜色层
            // 定框、图层定界，详见 CoverFrame 注释
            CoverFrame(coverURL: item.coverURL, cornerRadius: 14)
                .coverBlur(source: moduleId, explore: true)

            Text(item.title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                // 预留两行高度（修复轮 15，UI-3）：一行
                // 标题与两行标题的格子等高，网格行对齐
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if item.totalEpisodes > 0 {
                Text("共 \(item.totalEpisodes) 集")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 首页加载骨架（修复轮 17）：与真实网格同列宽的占位
/// 格子（封面块 + 标题条），轻微呼吸透明度；只在无
/// 缓存冷启动的加载期出现，有缓存时直接秒显内容
private struct HomeSkeletonGrid: View {
    @State private var pulsing = false

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 104), spacing: 12)],
            spacing: 14
        ) {
            ForEach(0..<9, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(.quaternary)
                        .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(.quaternary)
                        .frame(height: 10)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(.quaternary)
                        .frame(width: 56, height: 10)
                }
            }
        }
        .opacity(pulsing ? 0.55 : 1)
        .animation(
            .easeInOut(duration: 0.9)
                .repeatForever(autoreverses: true),
            value: pulsing
        )
        .onAppear { pulsing = true }
    }
}
