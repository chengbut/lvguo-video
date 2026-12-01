import SwiftUI
import UIKit

/// 站源页视图模式（修复轮 17）：推荐流（默认）/ 网格
/// （原有实现）。切换状态不持久化，每次冷启动回推荐流
enum StationViewMode {
    case feed
    case grid
}

// MARK: - 首页目录缓存（修复轮 17）

/// 首页冷启动缓存：上次成功的首页载荷（分类 + 选中
/// 分类 + 第一页条目）按模块 id 落盘。冷启动先渲染
/// 缓存、后台刷新替换，模块慢/断网时首页不再整屏
/// 转圈；无缓存时才走加载态。只存第一页——分页结果
/// 不进缓存（冷启动看到的是最新第一页即可，后续页
/// 由刷新与滚动重新拉取）
enum HomeCatalogCache {
    struct Payload {
        var categories: [CatalogCategory]
        var selectedCategory: String
        var items: [DramaItem]
        var hasMore: Bool
    }

    private static func fileURL(moduleId: String) -> URL {
        let safe = moduleId.map { character -> Character in
            character.isLetter || character.isNumber || character == "-"
                ? character : "_"
        }
        return AppData.directory.appendingPathComponent(
            "home-cache-\(String(safe)).json"
        )
    }

    static func load(moduleId: String) -> Payload? {
        guard let dict = AppData.readJSONDictionary(fileURL(moduleId: moduleId)),
              let rawItems = dict["items"] as? [Any] else {
            return nil
        }
        let items = rawItems.compactMap { entry -> DramaItem? in
            guard let item = entry as? [String: Any] else { return nil }
            return DramaItem(
                id: JSON.dictString(item["id"]),
                source: JSON.dictString(item["source"]),
                sourceId: JSON.dictString(item["sourceId"]),
                title: JSON.dictString(item["title"]),
                desc: JSON.dictString(item["desc"]),
                coverURL: JSON.dictString(item["coverURL"]),
                totalEpisodes: JSON.dictInt(item["totalEpisodes"])
            )
        }
        guard !items.isEmpty else { return nil }
        let categories = (dict["categories"] as? [Any] ?? []).compactMap {
            entry -> CatalogCategory? in
            guard let category = entry as? [String: Any] else { return nil }
            let id = JSON.dictString(category["id"])
            guard !id.isEmpty else { return nil }
            return CatalogCategory(
                id: id, name: JSON.dictString(category["name"])
            )
        }
        return Payload(
            categories: categories,
            selectedCategory: JSON.dictString(dict["selectedCategory"]),
            items: items,
            hasMore: JSON.dictBool(dict["hasMore"])
        )
    }

    static func save(moduleId: String, payload: Payload) {
        let dict: [String: Any] = [
            "categories": payload.categories.map {
                ["id": $0.id, "name": $0.name]
            },
            "selectedCategory": payload.selectedCategory,
            "items": payload.items.map { item in
                [
                    "id": item.id,
                    "source": item.source,
                    "sourceId": item.sourceId,
                    "title": item.title,
                    "desc": item.desc,
                    "coverURL": item.coverURL,
                    "totalEpisodes": item.totalEpisodes,
                ] as [String: Any]
            },
            "hasMore": payload.hasMore,
            "savedAt": AppData.isoString(Date()),
        ]
        AppData.writeJSON(dict, to: fileURL(moduleId: moduleId))
    }
}

// MARK: - 站源播放组装（推荐流与详情页同一套语义）

/// 站源播放组装工厂（修复轮 17）：把详情页的会话组装
/// （进度写历史、上下集/选集重新取址、取址失败原文透
/// 出、弹幕任务注入、续播集/续播点计算、计划→请求）
/// 抽成静态函数供推荐流复用，语义与 DramaDetailView
/// 逐项一致；详情页自身的实现不动。播放链只经
/// PlaybackEngine 与 ModuleProvider.resolveMedia，
/// 没有第二套取流逻辑
enum StationPlaybackFactory {
    /// 详情结果与列表条目合并（detail 字段为空时回落
    /// 列表值，与详情页 displayDrama 同规则）
    static func mergedDrama(
        detail: DramaItem, fallback: DramaItem
    ) -> DramaItem {
        var merged = detail
        if merged.coverURL.isEmpty { merged.coverURL = fallback.coverURL }
        if merged.title.isEmpty { merged.title = fallback.title }
        if merged.totalEpisodes <= 0 {
            merged.totalEpisodes = fallback.totalEpisodes
        }
        if merged.desc.isEmpty { merged.desc = fallback.desc }
        if merged.sourceId.isEmpty { merged.sourceId = fallback.sourceId }
        return merged
    }

    /// 续播目标集下标：按历史集号在最新选集里匹配；
    /// 没有历史时从第一集开始（与详情页 resumeIndex 一致）
    static func resumeIndex(
        chapters: [ChapterItem], entry: StationHistoryEntry?
    ) -> Int {
        guard !chapters.isEmpty else { return 0 }
        guard let entry else { return 0 }
        let episodeNumber = Int(entry.episodeLabel) ?? entry.episodeIndex + 1
        return HistoryResume.chapterIndex(
            chapters: chapters, episodeNumber: episodeNumber,
            finished: entry.finished
        ) ?? 0
    }

    /// 续播起始秒数：只有「正是历史里那一集（按集号
    /// 比对）且没看完」才带进度，其余从头（与详情页
    /// play 的 _startAt 规则一致）
    static func resumeStart(
        chapters: [ChapterItem], index: Int,
        entry: StationHistoryEntry?
    ) -> Double {
        guard chapters.indices.contains(index),
              let entry, !entry.finished,
              Int(chapters[index].episodeLabel) != nil,
              Int(chapters[index].episodeLabel) == Int(entry.episodeLabel)
        else { return 0 }
        return entry.position
    }

    /// 播放计划 → 播放请求（与详情页 requestFromPlan 一致）
    static func requestFromPlan(
        _ plan: MediaPlan, provider: ModuleProvider,
        title: String, start: Double
    ) -> PlaybackRequest? {
        guard plan.isPlayable else { return nil }
        let variants = plan.variants.filter(\.isPlayable).map { variant in
            PlaybackVariant(
                quality: variant.quality,
                url: URL(string: variant.url),
                playlistText: variant.playlistText.isEmpty
                    ? nil : variant.playlistText,
                headers: variant.headers,
                decryptionKeyHex: variant.decryptionKeyHex
            )
        }
        return PlaybackRequest(
            url: URL(string: plan.url),
            playlistText: plan.playlistText.isEmpty ? nil : plan.playlistText,
            headers: plan.headers,
            title: title,
            startPosition: start,
            variants: variants,
            quality: plan.quality,
            sourceId: provider.manifest.id,
            expectedDuration: Double(plan.durationMs) / 1000,
            decryptionKeyHex: plan.decryptionKeyHex
        )
    }

    /// 组装一次播放会话（与详情页 makeSession 一致）：
    /// 进度回调写历史，上下集/选集 handler 自行推进
    /// session.index 并重新取址，失败原文写进
    /// session.lastError 供播放页透出
    static func makeSession(
        provider: ModuleProvider, drama: DramaItem,
        chapters: [ChapterItem], startIndex: Int,
        historyStore: HistoryStore, settings: SettingsStore
    ) -> PlaybackSession {
        let session = PlaybackSession()
        session.index = startIndex
        session.canPrevious = startIndex > 0
        session.canNext = startIndex < chapters.count - 1
        session.displayTitle = drama.title
        session.coverURL = drama.coverURL
        session.episodeLabels = chapters.map(\.episodeLabel)
        session.onProgress = { session, position, duration in
            // 工厂在非隔离上下文组装会话：条目是纯值类型，
            // 可当场拼装；写历史须回主线程执行（设置与
            // 历史存储都是主线程隔离的，详情页同代码因
            // 身处 View 上下文才可直写）
            let entry: StationHistoryEntry = {
                var entry = StationHistoryEntry()
                entry.dramaId = drama.id
                entry.source = drama.source.isEmpty
                    ? provider.manifest.id : drama.source
                entry.sourceId = drama.sourceId
                entry.title = drama.title
                entry.coverURL = drama.coverURL
                entry.totalEpisodes = drama.totalEpisodes
                entry.episodeIndex = session.index
                entry.episodeLabel = chapters.indices.contains(session.index)
                    ? chapters[session.index].episodeLabel
                    : "\(session.index + 1)"
                entry.position = position
                entry.duration = duration
                entry.updatedAt = Date()
                return entry
            }()
            Task { @MainActor in
                guard settings.recordHistory else { return }
                historyStore.record(entry)
            }
        }
        session.onNext = { session in
            let next = session.index + 1
            guard chapters.indices.contains(next) else { return nil }
            session.index = next
            session.canPrevious = true
            session.canNext = next < chapters.count - 1
            return await resolveRequest(
                provider: provider, drama: drama, chapters: chapters,
                index: next, startPosition: 0, session: session
            )
        }
        session.onPrevious = { session in
            let previous = session.index - 1
            guard chapters.indices.contains(previous) else { return nil }
            session.index = previous
            session.canPrevious = previous > 0
            session.canNext = true
            return await resolveRequest(
                provider: provider, drama: drama, chapters: chapters,
                index: previous, startPosition: 0, session: session
            )
        }
        session.onSelectEpisode = { session, index in
            guard chapters.indices.contains(index) else { return nil }
            session.index = index
            session.canPrevious = index > 0
            session.canNext = index < chapters.count - 1
            return await resolveRequest(
                provider: provider, drama: drama, chapters: chapters,
                index: index, startPosition: 0, session: session
            )
        }
        session.onRefresh = { session in
            await resolveRequest(
                provider: provider, drama: drama, chapters: chapters,
                index: session.index, startPosition: 0, session: session
            )
        }
        // 弹幕数据源：模块声明弹幕能力才注入（流内不
        // 渲染弹幕，注入是给点开后的全屏页用的，与
        // 详情页口径一致）
        if provider.supportsDanmaku {
            session.danmakuProvider = provider
            session.danmakuTaskForEpisode = { index in
                guard chapters.indices.contains(index) else { return nil }
                return ModuleProvider.mediaTask(
                    drama: drama, chapter: chapters[index],
                    index: index, total: chapters.count
                )
            }
        }
        return session
    }

    /// 取址（与详情页 resolveRequest 一致）：失败把
    /// 原始错误写进 session.lastError 并返回 nil
    static func resolveRequest(
        provider: ModuleProvider, drama: DramaItem,
        chapters: [ChapterItem], index: Int,
        startPosition: Double, session: PlaybackSession
    ) async -> PlaybackRequest? {
        guard chapters.indices.contains(index) else { return nil }
        do {
            let plan = try await provider.resolveMedia(
                drama: drama,
                chapter: chapters[index],
                index: index,
                total: chapters.count
            )
            guard let request = requestFromPlan(
                plan,
                provider: provider,
                title: "\(drama.title) · \(chapters[index].episodeLabel)",
                start: startPosition
            ) else {
                session.lastError = "模块没有返回可播放地址"
                return nil
            }
            return request
        } catch {
            session.lastError = error.localizedDescription
            return nil
        }
    }
}

/// 推荐流的详情缓存：按剧 id 缓存 detail 结果（合并
/// 后的剧目 + 集数列表）。当前条激活时取详情定续播
/// 集，下一条只预取详情进这里、不解析媒体（修复轮
/// 17 规格）；失败不缓存，下次再试
final class FeedDetailCache {
    private var storage: [String: (drama: DramaItem, chapters: [ChapterItem])] = [:]

    func detail(
        for item: DramaItem, provider: ModuleProvider
    ) async -> (drama: DramaItem, chapters: [ChapterItem])? {
        if let cached = storage[item.id] { return cached }
        do {
            let result = try await provider.detail(sourceId: item.sourceId)
            let value = (
                drama: StationPlaybackFactory.mergedDrama(
                    detail: result.drama, fallback: item
                ),
                chapters: result.chapters
            )
            storage[item.id] = value
            return value
        } catch {
            return nil
        }
    }

    /// 预取下一条详情（不解析媒体）
    func prefetch(_ item: DramaItem, provider: ModuleProvider) {
        guard storage[item.id] == nil else { return }
        Task { _ = await detail(for: item, provider: provider) }
    }
}

// MARK: - 红果式竖滑推荐流（修复轮 17）

/// 推荐流播放挂起闸门（修复轮 18）：离开推荐流的
/// 一切路径（切标签页、推入子页、App 进后台、流
/// 视图被移除）都经它暂停当前条，回来再恢复——挂起
/// 条件由 StationFeedView 汇总（标签选中态 + 场景
/// 阶段 + 首页导航挂起），条目只观察这一个开关
final class FeedPlaybackGate: ObservableObject {
    @Published var suspended = false
}

/// 站源推荐流：全屏条目上下滑动切换（分页吸附），
/// 每条是一部剧，滑到即自动播放（有历史播历史集数/
/// 进度，没有播第 1 集，有声播放），滑走暂停；点条目
/// 进现有全屏 PlayerPage 并接续同一集/进度。数据 =
/// 站源首页主推荐列表（网格同源同序、按 id 去重），
/// 滚近尾部时按页续拉。播放面与全屏页同一套表面
/// 视图（PlayerLayerView / SoftwarePlayerSurface）+
/// 同一个 PlaybackEngine 类，内核路由/CENC/带头处理
/// 全走现成逻辑；只解析当前条，下一条只预取详情
struct StationFeedView: View {
    let provider: ModuleProvider
    let categoryId: String
    let initialItems: [DramaItem]
    let initialPage: Int
    let initialHasMore: Bool
    /// 首页导航挂起（修复轮 18）：页头点搜索等推入
    /// 子页时由 HomeView 置位，流暂停；回到首页复位
    var navSuspended: Bool = false

    @EnvironmentObject private var tabSelection: TabSelectionStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var items: [DramaItem] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var loadingMore = false
    @State private var activeId: String?
    @State private var detailCache = FeedDetailCache()
    @StateObject private var gate = FeedPlaybackGate()

    var body: some View {
        // 真全屏（修复轮 18）：流整体忽略安全区，条目
        // 高度用 GeometryReader 实测的整屏高（含安全
        // 区）逐条钉死——旧版靠 containerRelativeFrame
        // 取高，真机上塌陷成封面比例（一屏挤多条、
        // 分页与可见性判定全乱），是「不是全屏」与
        // 「不播放」的共同土壤
        GeometryReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        FeedCellView(
                            item: item,
                            provider: provider,
                            isActive: item.id == activeId,
                            detailCache: detailCache,
                            gate: gate,
                            cellSize: proxy.size
                        )
                        .frame(
                            width: proxy.size.width,
                            height: proxy.size.height
                        )
                        .id(item.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $activeId)
        }
        .ignoresSafeArea()
        .background(Color.black)
        .onAppear {
            if items.isEmpty {
                var seen = Set<String>()
                items = initialItems.filter { seen.insert($0.id).inserted }
                page = initialPage
                hasMore = initialHasMore
                activeId = items.first?.id
                prefetchNextAndMaybeLoadMore()
            }
            updateGate()
        }
        .onDisappear {
            gate.suspended = true
        }
        .onChange(of: activeId) { _, _ in
            prefetchNextAndMaybeLoadMore()
        }
        .onChange(of: scenePhase) { _, _ in updateGate() }
        .onChange(of: tabSelection.selected) { _, _ in updateGate() }
        .onChange(of: navSuspended) { _, _ in updateGate() }
    }

    /// 挂起条件汇总（修复轮 18）：导航推入子页 /
    /// App 不在前台 / 不在首页标签——任一成立即挂起；
    /// 全不成立才允许播。onDisappear 单独置挂起
    /// （流被切走时 scenePhase 与标签都未变）
    private func updateGate() {
        gate.suspended = navSuspended
            || scenePhase != .active
            || tabSelection.selected != TabSelectionStore.home
    }

    private var activeIndex: Int? {
        guard let activeId else { return nil }
        return items.firstIndex { $0.id == activeId }
    }

    /// 滑到新条目时：预取下一条详情（不解析媒体）；
    /// 接近尾部（距尾 3 条）时续拉下一页并去重追加
    private func prefetchNextAndMaybeLoadMore() {
        guard let index = activeIndex else { return }
        if items.indices.contains(index + 1) {
            detailCache.prefetch(items[index + 1], provider: provider)
        }
        if hasMore, !loadingMore, index >= items.count - 3 {
            loadingMore = true
            Task {
                defer { loadingMore = false }
                do {
                    let next = page + 1
                    let result = try await provider.catalogPage(
                        page: next, category: categoryId
                    )
                    var seen = Set(items.map(\.id))
                    items.append(contentsOf: result.items.filter {
                        seen.insert($0.id).inserted
                    })
                    page = next
                    hasMore = result.hasMore
                } catch {
                    // 续拉失败保持现状，下次滑动再试
                }
            }
        }
    }
}

/// 推荐流的一条：封面打底（加载/失败/解析中占位），
/// 激活时组装会话并经 PlaybackEngine 自动播放；底部
/// 叠加剧名/集数标签/简介一行与全屏入口提示。流内
/// 不显示弹幕、不显示控件层——点按整条进全屏页
private struct FeedCellView: View {
    let item: DramaItem
    let provider: ModuleProvider
    let isActive: Bool
    let detailCache: FeedDetailCache
    @ObservedObject var gate: FeedPlaybackGate
    /// 条目实测尺寸（修复轮 20）：由外层 GeometryReader
    /// 传入，条目内封面 / 双内核表面 / 信息层一律按它
    /// 钉死——旧版各层吃 ZStack 协商尺寸，播放表面的
    /// fitting 尺寸（视频 1080 宽 → ≈540）把整个条目
    /// 撑宽，信息层按撑大后的宽度排版、居中后剧名与
    /// 简介左右出界（2.0.3 图 1，与播放页轮 19 同源）
    let cellSize: CGSize

    @EnvironmentObject private var historyStore: HistoryStore
    @EnvironmentObject private var settings: SettingsStore

    @StateObject private var engine = PlaybackEngine()
    @StateObject private var pipBridge = PiPBridge()
    @StateObject private var softwarePipBridge = SoftwarePiPBridge()

    @State private var drama: DramaItem
    @State private var chapters: [ChapterItem] = []
    @State private var session: PlaybackSession?
    @State private var started = false
    @State private var activating = false
    @State private var resolving = false
    @State private var failed = false
    @State private var openingFull = false
    @State private var showPlayer = false
    @State private var fullRequest: PlaybackRequest?
    /// 激活代次（修复轮 18）：每次新激活自增，滑走
    /// 也自增；在途的旧激活在每个 await 后核对代次，
    /// 过期就无声收手、不许碰新激活的状态
    @State private var activationGeneration = 0
    /// 延迟关停（修复轮 18）：条目消失先只暂停，关停
    /// 排到 2 秒后且可被重新出现取消——见 onDisappear
    @State private var pendingShutdown: Task<Void, Never>?

    init(
        item: DramaItem, provider: ModuleProvider,
        isActive: Bool, detailCache: FeedDetailCache,
        gate: FeedPlaybackGate, cellSize: CGSize
    ) {
        self.item = item
        self.provider = provider
        self.isActive = isActive
        self.detailCache = detailCache
        _gate = ObservedObject(wrappedValue: gate)
        self.cellSize = cellSize
        _drama = State(initialValue: item)
    }

    /// 底部信息区避让高度（修复轮 19）：条目整屏出血，
    /// 系统悬浮标签栏压在画面底部（2.0.2 真机图 B 实测
    /// 标签栏上沿距屏底 ≈84pt），旧版信息区底边距只
    /// 18pt，简介整行钻到标签栏后面被压住、左右裁切。
    /// 现底边距 = 窗口安全区底（真机 34）+ 标签栏区
    /// 62 = 96：信息区底边落在距屏底 96pt 处，在标签
    /// 栏上沿上方再留 ≈12pt 间隔。安全区读 UIKit key
    /// window（与播放页 windowSafeInsets 同源：本视图
    /// 链整体 ignoresSafeArea，SwiftUI 安全区恒为 0
    /// 不可用）；取不到窗口回落 34
    private var feedBottomInset: CGFloat {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first
        let bottom = scene?.keyWindow?.safeAreaInsets.bottom ?? 34
        return bottom + 62
    }

    /// 画面填充：竖屏内容裁切铺满（红果式全屏观感），
    /// 横屏内容等比适配不裁切；尺寸未知前按竖屏处理
    private var feedFit: VideoFitMode {
        let size = engine.activeKernel == .software
            ? engine.softwarePresentationSize
            : engine.presentationSize
        guard size.width > 0, size.height > 0 else { return .crop }
        return size.height >= size.width ? .crop : .auto
    }

    var body: some View {
        ZStack {
            Color.black
            // 封面打底：解析中/失败时就是占位画面
            if !item.coverURL.isEmpty {
                CoverImageView(
                    url: URL(string: item.coverURL), maxPixelSize: 720
                )
                // 封面按条目尺寸钉死（修复轮 20）：不再用
                // maxWidth/.infinity 吃协商尺寸
                .frame(width: cellSize.width, height: cellSize.height)
                .clipped()
                .coverBlur(source: provider.manifest.id, explore: true)
            }
            // 播放面：与全屏页同一套表面视图（系统内核
            // PlayerLayerView / 软件内核 SoftwarePlayer
            // Surface），按引擎活动内核切换
            if started {
                if engine.activeKernel == .software,
                   let softwareRequest = engine.softwareRequest {
                    SoftwarePlayerSurface(
                        request: softwareRequest,
                        engine: engine,
                        fit: feedFit,
                        muted: engine.player.isMuted,
                        pipBridge: softwarePipBridge
                    )
                    // 表面按条目尺寸钉死（修复轮 20）：这是
                    // 条目协商宽膨胀的源头——不钉死时条目被
                    // 撑到 ≈540 宽，信息层跟着出界
                    .frame(width: cellSize.width, height: cellSize.height)
                } else {
                    PlayerLayerView(
                        player: engine.player,
                        fit: feedFit,
                        videoSize: engine.presentationSize,
                        pipBridge: pipBridge
                    )
                    .frame(width: cellSize.width, height: cellSize.height)
                }
            }
            // 底部信息层（不吃手势，点按整条进全屏）；
            // 渐变罩高度随信息区上移加高（修复轮 19），
            // 保证抬高后的标题/简介仍压在渐变上可读
            VStack {
                Spacer()
                LinearGradient(
                    colors: [.clear, .black.opacity(0.65)],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 250)
            }
            .allowsHitTesting(false)
            // 信息区顺序（修复轮 19，用户 21:13 定）：
            // 剧名（主标题、整行）→ 集数/状态行 → 简介
            // （最多两行）→ 全屏提示；整区上移避让悬浮
            // 标签栏（见 feedBottomInset），不再钻到
            // 标签栏后面被压住裁切（2.0.2 真机图 B）
            VStack(alignment: .leading, spacing: 6) {
                Spacer()
                Text(drama.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if let label = currentEpisodeLabel {
                        Text("第 \(label) 集")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.22), in: Capsule())
                    } else if drama.totalEpisodes > 0 {
                        Text("共 \(drama.totalEpisodes) 集")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.22), in: Capsule())
                    }
                    if resolving {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                            Text("正在打开…")
                                .font(.caption)
                        }
                        .foregroundStyle(.white.opacity(0.85))
                    } else if failed {
                        Text("打开失败，点按重试")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                if !drama.desc.isEmpty {
                    Text(drama.desc)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2)
                }
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption2)
                    Text("点击全屏观看")
                        .font(.caption2)
                }
                .foregroundStyle(.white.opacity(0.6))
                .padding(.top, 2)
            }
            // 宽度钉死条目宽、横向内边距收进宽度内（修复
            // 轮 20）：旧版 frame(maxWidth:.infinity) 吃了
            // 被表面撑大的协商宽、padding 还加在 frame
            // 外侧，文字按 ≈540 宽排版后居中裁切——剧名
            // 只剩末字、简介两行左右出界（2.0.3 图 1 量
            // 图：简介每行实排 42 字以上，屏内应为 30 字）
            .padding(.horizontal, 16)
            .frame(width: cellSize.width, alignment: .leading)
            .padding(.bottom, feedBottomInset)
            .allowsHitTesting(false)
            if openingFull {
                ProgressView()
                    .tint(.white)
                    .padding(14)
                    .background(.black.opacity(0.45), in: Circle())
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { handleTap() }
        .onAppear {
            // 重新出现先撤销待关停（修复轮 18）：布局
            // 抖动造成的瞬时消失不许再把引擎关死
            pendingShutdown?.cancel()
            pendingShutdown = nil
            if isActive, !gate.suspended {
                Task { await activateIfNeeded() }
            }
        }
        .onChange(of: isActive) { _, active in
            if active {
                if !gate.suspended {
                    Task { await activateIfNeeded() }
                }
            } else {
                // 滑走：在途激活作废（代次自增，旧任务
                // 在 await 后自会收手，其 defer 也随之
                // 失效——激活/解析标记在这里一并复位）；
                // 引擎暂停保留，滑回来直接续放、不重新解析
                activationGeneration += 1
                activating = false
                resolving = false
                engine.pause()
            }
        }
        .onChange(of: gate.suspended) { _, suspended in
            // 离开自动暂停（修复轮 18）：切标签页/推入
            // 子页/App 进后台由闸门汇总，当前条一律
            // 暂停；回来且仍是当前条时恢复播放
            if suspended {
                if isActive { engine.pause() }
            } else if isActive {
                Task { await activateIfNeeded() }
            }
        }
        .onDisappear {
            // 修复轮 18（推荐流不播放的根因修复）：旧版
            // 在这里无条件 engine.shutdown()——而它是一
            // 次性关停（卸条目、失效全部观察、关停资源
            // 代理）。首屏布局未稳时 LazyVStack 会回收/
            // 重建条目视图，活动条目在详情+取址的数秒
            // 等待里只要被回收一次，引擎就被永久关死；
            // 条目以同一 identity 回来时 @State 保留
            // （started/会话都在），重入分支只 play()
            // 不 reload，最终稳定停在「有会话、不转圈、
            // 不报错、只有封面」。现改：消失先只暂停，
            // 关停排到 2 秒后、且重新出现/打开全屏盖
            // 都能取消；真被回收的条目靠表面 dismantle
            // 与引擎 deinit 收尾
            engine.pause()
            guard !showPlayer else { return }
            pendingShutdown?.cancel()
            let engine = engine
            pendingShutdown = Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                engine.shutdown()
            }
        }
        .fullScreenCover(isPresented: $showPlayer) {
            if let fullRequest, let session {
                PlayerPage(request: fullRequest, session: session)
            }
        }
        .onChange(of: showPlayer) { _, shown in
            if shown {
                // 全屏盖打开：待关停撤销（盖关回来还要续放）
                pendingShutdown?.cancel()
                pendingShutdown = nil
            }
            // 从全屏返回：按历史对齐集数/进度后续放
            if !shown, isActive {
                Task { await activateIfNeeded() }
            }
        }
    }

    private var currentEpisodeLabel: String? {
        guard let session,
              chapters.indices.contains(session.index) else { return nil }
        return chapters[session.index].episodeLabel
    }

    private func handleTap() {
        if failed {
            started = false
            Task { await activateIfNeeded() }
            return
        }
        guard started, session != nil, !openingFull else { return }
        openFullScreen()
    }

    /// 激活：首次组装会话并解析当前集（只解析当前条）；
    /// 再次激活（滑回/全屏返回）不重新解析，按历史
    /// 对齐集数与进度后续放。
    /// 修复轮 18：① 重入先验活——引擎已 idle（被关停
    /// 过/从未真正装载）时只 play() 是空转，整段重新
    /// 激活；② 全程代次守门，滑走后在途的旧激活在
    /// await 后无声收手，不碰新激活的状态；③ 每一环
    /// 落日记（旧版激活链零日记，失败无从取证）
    private func activateIfNeeded() async {
        if started {
            // 已有激活在途：它会把流程走完，不叠第二份
            if activating { return }
            if engine.phase == .idle {
                started = false
            } else {
                syncFromHistory()
                if engine.phase != .failed { engine.play() }
                return
            }
        }
        guard !activating else { return }
        activating = true
        activationGeneration += 1
        let generation = activationGeneration
        started = true
        failed = false
        resolving = true
        defer {
            if generation == activationGeneration {
                resolving = false
                activating = false
            }
        }
        DiaryStore.shared.add("推荐流激活开始：《\(item.title)》拉详情")
        PlaybackEngine.configureAudioSession()
        guard let detail = await detailCache.detail(
            for: item, provider: provider
        ), !detail.chapters.isEmpty else {
            guard generation == activationGeneration else { return }
            DiaryStore.shared.add(
                "推荐流激活失败：《\(item.title)》详情为空或拉取失败"
            )
            failed = true
            started = false
            return
        }
        guard generation == activationGeneration else { return }
        drama = detail.drama
        chapters = detail.chapters
        let entry = historyStore.entry(forDramaId: drama.id)
        let index = StationPlaybackFactory.resumeIndex(
            chapters: chapters, entry: entry
        )
        let start = StationPlaybackFactory.resumeStart(
            chapters: chapters, index: index, entry: entry
        )
        let newSession = StationPlaybackFactory.makeSession(
            provider: provider, drama: drama, chapters: chapters,
            startIndex: index, historyStore: historyStore,
            settings: settings
        )
        session = newSession
        wireEngine(session: newSession)
        DiaryStore.shared.add(
            "推荐流激活：《\(drama.title)》详情到手（共 \(chapters.count) 集，播第 \(index + 1) 集），开始取址"
        )
        guard let request = await StationPlaybackFactory.resolveRequest(
            provider: provider, drama: drama, chapters: chapters,
            index: index, startPosition: start, session: newSession
        ) else {
            guard generation == activationGeneration else { return }
            DiaryStore.shared.add(
                "推荐流激活失败：《\(drama.title)》取址失败：\(newSession.lastError ?? "未知")"
            )
            failed = true
            started = false
            return
        }
        guard generation == activationGeneration else { return }
        // 取址期间被挂起（切标签/进后台）：不装载，
        // 留 started + idle，闸门恢复时重入会整段重来
        guard !gate.suspended else {
            DiaryStore.shared.add(
                "推荐流激活：《\(drama.title)》已取址但当前被挂起，暂不装载"
            )
            return
        }
        DiaryStore.shared.add(
            "推荐流激活：《\(drama.title)》已取址，装载引擎开始播放"
        )
        engine.load(effectiveRequest(request), autoplay: true)
    }

    /// 引擎接线（与全屏页同语义的最小集）：进度写历史
    /// （经会话）、播完/片尾自动连播下一集、失败恢复
    /// 先重新取址。流内有声播放：不套全屏页的「默认
    /// 静音」设置（推荐流规格为有声）
    private func wireEngine(session: PlaybackSession) {
        engine.playbackRate = Float(settings.speed)
        engine.outroThreshold = settings.autoAdvance
            ? Double(settings.skipOutroSeconds) : 0
        engine.onProgress = { position, duration in
            session.onProgress?(session, position, duration)
        }
        engine.onEnded = {
            guard settings.autoAdvance else { return }
            Task { await advanceEpisode(session: session) }
        }
        engine.onOutroReached = {
            guard settings.autoAdvance else { return }
            Task { await advanceEpisode(session: session) }
        }
        engine.onRecover = { _, _ in
            await session.onRefresh?(session)
        }
    }

    private func advanceEpisode(session: PlaybackSession) async {
        guard let request = await session.onNext?(session) else { return }
        engine.load(request, autoplay: true, isSwitch: true)
    }

    /// 跳过片头（与全屏页 effectiveRequest 一致）
    private func effectiveRequest(_ base: PlaybackRequest) -> PlaybackRequest {
        var result = base
        let intro = Double(settings.skipIntroSeconds)
        if intro > 0, result.startPosition < intro {
            result.startPosition = intro
        }
        return result
    }

    /// 与历史对齐（全屏页播过之后）：集数变了走会话
    /// 选集重开，集数没变只 seek 到历史进度
    private func syncFromHistory() {
        guard let session,
              let entry = historyStore.entry(forDramaId: drama.id)
        else { return }
        let historyIndex = StationPlaybackFactory.resumeIndex(
            chapters: chapters, entry: entry
        )
        if historyIndex != session.index {
            Task {
                if let request = await session.onSelectEpisode?(
                    session, historyIndex
                ) {
                    engine.load(
                        effectiveRequest(request),
                        autoplay: true, isSwitch: true
                    )
                }
            }
        } else if !entry.finished,
                  abs(entry.position - engine.currentTime) > 3 {
            engine.seek(to: entry.position)
        }
    }

    /// 点条目进全屏：以流内当前集/当前进度重新取址组
    /// 装请求（签名地址新鲜度与详情页点播同口径），会
    /// 话共用同一个，进度与选集状态无缝接续
    private func openFullScreen() {
        guard let session else { return }
        openingFull = true
        engine.pause()
        Task {
            defer { openingFull = false }
            let position = engine.currentTime
            guard let request = await StationPlaybackFactory.resolveRequest(
                provider: provider, drama: drama, chapters: chapters,
                index: session.index, startPosition: position,
                session: session
            ) else {
                failed = true
                return
            }
            fullRequest = request
            showPlayer = true
        }
    }
}
