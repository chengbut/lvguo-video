import SwiftUI
import UIKit
import Combine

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
        let episodeNumber = entry.episodeNumber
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
            decryptionKeyHex: plan.decryptionKeyHex,
            // 本工厂只供推荐流（详情页有自己的组装）：
            // 请求一律带馈流标记，缓冲定参按标记分流
            isFeedContext: true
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
                entry.normalizeSourceId()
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
            // 预解析命中（修复轮 25）：切集跳过取址
            if let cached = session.cachedEpisode(next) { return cached }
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
            // 预解析命中（修复轮 25）：切集跳过取址
            if let cached = session.cachedEpisode(previous) { return cached }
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
            // 预解析命中（修复轮 25）：选集跳过取址
            if let cached = session.cachedEpisode(index) { return cached }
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
        // 相邻集预解析（修复轮 25）：只取址存缓存，
        // 不推进 index；失败静默（切集时会正常再取）
        session.onPrefetchEpisode = { session, index in
            guard chapters.indices.contains(index),
                  session.cachedEpisode(index) == nil else { return }
            if let request = await resolveRequest(
                provider: provider, drama: drama, chapters: chapters,
                index: index, startPosition: 0, session: session
            ) {
                session.episodeCache[index] = (request, Date())
            }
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

// MARK: - 推荐流已看记录（修复轮 23）

/// 推荐流已看记录：条目成为当前条即记一笔、落盘
/// 保留最近 300 条。冷启动排序时未看的优先（见
/// StationFeedView.freshOrder）——用户定的口径是
/// 「每次打开先推没看过的，看完一轮再循环」
enum FeedSeenStore {
    private static let cap = 300
    private static var cachedIDs: [String]?

    private static var fileURL: URL {
        AppData.directory.appendingPathComponent("feed-seen.json")
    }

    static func seenIDs() -> Set<String> { Set(loadIDs()) }

    static func markSeen(_ id: String) {
        var ids = loadIDs()
        ids.removeAll { $0 == id }
        ids.append(id)
        if ids.count > cap {
            ids.removeFirst(ids.count - cap)
        }
        cachedIDs = ids
        AppData.writeJSON(["ids": ids], to: fileURL)
    }

    private static func loadIDs() -> [String] {
        if let cached = cachedIDs { return cached }
        let dict = AppData.readJSONDictionary(fileURL)
        let ids = (dict?["ids"] as? [Any] ?? []).compactMap {
            $0 as? String
        }
        cachedIDs = ids
        return ids
    }
}

// MARK: - 推荐流预解析缓存（修复轮 23）

/// 推荐流预解析缓存：下一条（与冷启动首条）在用户
/// 看当前条时提前把媒体地址也解析好——旧版只预取
/// 详情，切换时仍要整段等 resolveMedia，是「切换
/// 慢」的主段。命中条件：集号与激活时算出的一致、
/// 且解析时间在 5 分钟内（签名地址时效未知，超时
/// 不复用、宁可重新解析）；在途任务可被激活直接
/// await，同一条任务不重复取址
final class FeedResolveCache {
    private struct Entry {
        var request: PlaybackRequest
        var index: Int
        var createdAt: Date
    }

    private var storage: [String: Entry] = [:]
    private var inFlight: [String: Task<PlaybackRequest?, Never>] = [:]

    private static let freshness: TimeInterval = 300

    /// 预取失败退避（修复轮 35，请求节制）：同一模块
    /// 预解析连续失败满 3 次后，60 秒内不再为它发预
    /// 取——模块接口挂了的时候，推荐流预热/预取会一
    /// 轮轮重打同样的失败请求，既费流量也容易被对方
    /// 风控盯上。只限预取：用户点开的正片解析不走这
    /// 里、永不节流；预取成功一次即清零
    private var failureStreaks:
        [String: (count: Int, last: Date, skipLogged: Bool)] = [:]

    private func prefetchAllowed(moduleId: String) -> Bool {
        guard let streak = failureStreaks[moduleId],
              streak.count >= 3 else { return true }
        guard Date().timeIntervalSince(streak.last) < 60 else {
            return true
        }
        if !streak.skipLogged {
            failureStreaks[moduleId] = (
                streak.count, streak.last, true
            )
            DiaryStore.shared.add(
                "推荐流预取退避：模块 \(moduleId) 连续失败 "
                    + "\(streak.count) 次，60 秒内暂停预取"
                    + "（点开播放不受影响）"
            )
        }
        return false
    }

    private func notePrefetchResult(moduleId: String, success: Bool) {
        if success {
            failureStreaks[moduleId] = nil
        } else {
            let old = failureStreaks[moduleId]
            failureStreaks[moduleId] = (
                (old?.count ?? 0) + 1, Date(), old?.skipLogged ?? false
            )
        }
    }

    func prefetch(
        item: DramaItem, provider: ModuleProvider,
        detailCache: FeedDetailCache, entry: StationHistoryEntry?
    ) {
        let id = item.id
        guard storage[id] == nil, inFlight[id] == nil else { return }
        guard prefetchAllowed(moduleId: provider.manifest.id)
        else { return }
        let task = Task { [weak self] () -> PlaybackRequest? in
            // 先让出一拍：保证 inFlight 登记先于任务体
            // 推进（任务若在登记前跑完，自清会落空）
            await Task.yield()
            guard let self else { return nil }
            let resolved = await self.resolve(
                item: item, provider: provider,
                detailCache: detailCache, entry: entry
            )
            self.notePrefetchResult(
                moduleId: provider.manifest.id,
                success: resolved != nil
            )
            self.inFlight[id] = nil
            if let resolved {
                self.storage[id] = Entry(
                    request: resolved.request,
                    index: resolved.index,
                    createdAt: Date()
                )
                DiaryStore.shared.add(
                    "推荐流预解析完成：《\(item.title)》"
                        + "第 \(resolved.index + 1) 集地址已缓存"
                )
                // 预热同口径（2.2.3 补线）：地址一到
                // 手就把门控探完、整条流预下到本地，
                // 滑到这条时全是热的；两个 API 都异
                // 步静默，失败不影响预解析结果
                PlaybackEngine.warmVariantGate(for: resolved.request)
                LocalFileServer.shared.warmProxyFull(for: resolved.request)
            }
            return resolved?.request
        }
        inFlight[id] = task
    }

    /// 激活取缓存：新鲜且集号一致才给
    func take(item: DramaItem, index: Int) -> PlaybackRequest? {
        guard let entry = storage[item.id],
              entry.index == index,
              Date().timeIntervalSince(entry.createdAt) < Self.freshness
        else { return nil }
        return entry.request
    }

    /// 等在途预解析落地（没有在途任务立即返回）：
    /// 任务落地前已把结果写进 storage，调用方随后
    /// 用 take 取用（集号/新鲜度在那里统一把关）
    func awaitInFlight(id: String) async {
        guard let task = inFlight[id] else { return }
        _ = await task.value
    }

    private func resolve(
        item: DramaItem, provider: ModuleProvider,
        detailCache: FeedDetailCache, entry: StationHistoryEntry?
    ) async -> (request: PlaybackRequest, index: Int)? {
        guard let detail = await detailCache.detail(
            for: item, provider: provider
        ), !detail.chapters.isEmpty else { return nil }
        let index = StationPlaybackFactory.resumeIndex(
            chapters: detail.chapters, entry: entry
        )
        let start = StationPlaybackFactory.resumeStart(
            chapters: detail.chapters, index: index, entry: entry
        )
        // 取址的错误出口只需要一个会话壳承接
        // lastError；预解析失败静默（激活时会自己再
        // 解析并按重试流程报错）
        let scratch = PlaybackSession()
        guard let request = await StationPlaybackFactory.resolveRequest(
            provider: provider, drama: detail.drama,
            chapters: detail.chapters, index: index,
            startPosition: start, session: scratch
        ) else { return nil }
        return (request, index)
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
    /// 切条末帧交接（修复轮 36）：滑走的条把自己最
    /// 后一帧定格存进闸门，滑入的新条在自身首帧就
    /// 绪前拿它作过渡打底——切换瞬间不再整屏跳回
    /// 封面海报。仅软件内核有公开快照 API，系统内
    /// 核条目采不到帧、不交接（保持封面打底）
    @Published var handoffFrame: UIImage?
    @Published var handoffSourceId: String?
    /// 交接帧的捕获时刻（修复轮 37）：快照是异步的，
    /// 快滑时旧条快照可能晚于新条快照到达——存入门
    /// 时按捕获时刻比序，旧帧不许倒灌覆盖新帧。只作
    /// 比序用、不驱动视图，故不 @Published
    var handoffCapturedAt: Date = .distantPast
}

/// 站源推荐流：全屏条目上下滑动切换（分页吸附），
/// 每条是一部剧，滑到即自动播放（有历史播历史集数/
/// 进度，没有播第 1 集，有声播放），滑走暂停；点条目
/// 进现有全屏 PlayerPage 并接续同一集/进度。数据 =
/// 站源首页主推荐列表（网格同源同序、按 id 去重），
/// 滚近尾部时按页续拉。播放面与全屏页同一套表面
/// 视图（PlayerLayerView / SoftwarePlayerSurface）+
/// 同一个 PlaybackEngine 类，内核路由/CENC/带头处理
/// 全走现成逻辑；当前条解析播放，下一条预取详情 +
/// 预解析媒体地址（修复轮 23）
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
    @EnvironmentObject private var historyStore: HistoryStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var items: [DramaItem] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var loadingMore = false
    /// 冷启动扩池只做一次（修复轮 29）
    @State private var poolWidened = false
    /// 本实例绑定的分类（修复轮 29）：initialItems
    /// 变化时靠它区分「同分类新到货」与「切了分类」
    @State private var boundCategoryId = ""
    @State private var activeId: String?
    @State private var detailCache = FeedDetailCache()
    @State private var resolveCache = FeedResolveCache()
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
                            isNext: isNextItem(item),
                            isNextNext: isNextNextItem(item),
                            detailCache: detailCache,
                            resolveCache: resolveCache,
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
                boundCategoryId = categoryId
                var seen = Set<String>()
                let deduped = initialItems.filter {
                    seen.insert($0.id).inserted
                }
                // 冷启动新鲜序（修复轮 23）：未看打乱在
                // 前、已看打乱在后——每次打开先推没看
                // 过的，看完一轮再循环已看的
                items = Self.freshOrder(deduped)
                page = initialPage
                hasMore = initialHasMore
                activeId = items.first?.id
                if let first = items.first {
                    FeedSeenStore.markSeen(first.id)
                    // 首条提前预解析（修复轮 23）：馈流
                    // 一出现就开始取址，首条激活时多半
                    // 已落地或在途可等，省掉冷启动串行
                    // 等待（治「首个视频出画慢」）。修复
                    // 轮 29：详情也一并预取——旧版只预
                    // 解析地址，首条激活仍要串行等一整
                    // 轮详情拉取才轮到取址
                    detailCache.prefetch(first, provider: provider)
                    resolveCache.prefetch(
                        item: first, provider: provider,
                        detailCache: detailCache,
                        entry: historyStore.entry(
                            forDramaId: first.id)
                    )
                }
                prefetchNextAndMaybeLoadMore()
                // 扩池（修复轮 29，用户定「拉推荐是宿
                // 主的事」）：第一页池子太小、每次打开
                // 就那几部来回——后台多拉两页并进池，
                // 再把未播部分按未看优先重新洗牌（当
                // 前条与已播部分不动），每次打开 lineup
                // 都不一样，且不打扰正在播的条
                Task { await widenPool() }
            }
            updateGate()
        }
        .onDisappear {
            gate.suspended = true
        }
        .onChange(of: activeId) { _, newId in
            if let newId { FeedSeenStore.markSeen(newId) }
            prefetchNextAndMaybeLoadMore()
        }
        .onChange(of: initialItems) { _, newItems in
            handleFreshInitialItems(newItems)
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

    /// 是否紧邻当前条的下一条（修复轮 25）：引擎预
    /// 热的近身位（+1）
    private func isNextItem(_ item: DramaItem) -> Bool {
        guard let index = activeIndex else { return false }
        return items.indices.contains(index + 1)
            && items[index + 1].id == item.id
    }

    /// 是否当前条的下下条（2.2.14，根因 3）：影子
    /// 预开覆盖面从 +1 扩到 +2 的远位——快滑连跳时
    /// 落点条多半是它，只做地址预解析时落地还要付
    /// 整段门控 + 开流 + 首帧；与 +1 同口径预开到
    /// 首帧冻住待命，落到哪条接管哪条
    private func isNextNextItem(_ item: DramaItem) -> Bool {
        guard let index = activeIndex else { return false }
        return items.indices.contains(index + 2)
            && items[index + 2].id == item.id
    }

    /// 冷启动新鲜序（修复轮 23）：未看过的打乱在前、
    /// 已看过的打乱在后——先推没看过的，看完一轮再
    /// 循环已看的；两组各自随机，每次打开顺序不同。
    /// 网格模式不走本视图，仍是模块原序
    private static func freshOrder(
        _ source: [DramaItem]
    ) -> [DramaItem] {
        let seen = FeedSeenStore.seenIDs()
        let unseen = source.filter { !seen.contains($0.id) }.shuffled()
        let watched = source.filter { seen.contains($0.id) }.shuffled()
        if !watched.isEmpty {
            DiaryStore.shared.add(
                "推荐流冷启动排序：共 \(source.count) 条，"
                    + "未看 \(unseen.count) 条优先"
                    + "（已看记录 \(seen.count) 条）"
            )
        }
        return unseen + watched
    }

    /// 滑到新条目时：预取下一条详情 + 预解析下一条
    /// 媒体地址（修复轮 23，旧版只预取详情）；接近
    /// 尾部（距尾 3 条）时续拉下一页并去重追加
    private func prefetchNextAndMaybeLoadMore() {
        guard let index = activeIndex else { return }
        // 预取深度 2（修复轮 27，治「切换还是卡」）：
        // 旧版只预取下一条——取址（模块 JS + 网络签
        // 名）常要 1~3 秒，用户看一条停不到 2 秒就
        // 滑走时，下一条的预取还没落地、落地即冷启
        // 动。现在下两条都提前拉详情 + 预解析地址，
        // 给取址留出两条的观看时长；引擎预热（影子
        // 预开）2.2.14 起同为 +1/+2 两条（根因 3，
        // 见 isNextItem / isNextNextItem）
        for offset in [1, 2] {
            if items.indices.contains(index + offset) {
                let ahead = items[index + offset]
                detailCache.prefetch(ahead, provider: provider)
                resolveCache.prefetch(
                    item: ahead, provider: provider,
                    detailCache: detailCache,
                    entry: historyStore.entry(forDramaId: ahead.id)
                )
            }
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

    /// 首页刷新到货 / 切分类（修复轮 29）：本视图实
    /// 例不重建时 initialItems 会变——同分类的新第
    /// 一页把没见过的并进池尾再重排（模块刚给的新
    /// 剧也进来，每次打开换一批的另一半）；分类变
    /// 了整表重置到新分类（防跨分类串池）
    private func handleFreshInitialItems(_ newItems: [DramaItem]) {
        guard !items.isEmpty else { return }
        if boundCategoryId != categoryId {
            boundCategoryId = categoryId
            var seen = Set<String>()
            let deduped = newItems.filter {
                seen.insert($0.id).inserted
            }
            items = Self.freshOrder(deduped)
            page = initialPage
            hasMore = initialHasMore
            activeId = items.first?.id
            poolWidened = false
            if let first = items.first {
                FeedSeenStore.markSeen(first.id)
                detailCache.prefetch(first, provider: provider)
                resolveCache.prefetch(
                    item: first, provider: provider,
                    detailCache: detailCache,
                    entry: historyStore.entry(
                        forDramaId: first.id)
                )
            }
            prefetchNextAndMaybeLoadMore()
            Task { await widenPool() }
            return
        }
        var seen = Set(items.map(\.id))
        let fresh = newItems.filter {
            seen.insert($0.id).inserted
        }
        guard !fresh.isEmpty else { return }
        items.append(contentsOf: fresh)
        reorderUpcoming()
        prefetchNextAndMaybeLoadMore()
        DiaryStore.shared.add(
            "推荐流并入首页新到货 \(fresh.count) 条，"
                + "池共 \(items.count) 条"
        )
    }

    /// 冷启动扩池（修复轮 29）：后台多拉三页并进池
    /// 子（去重），再重排未播尾部。池子只来自模块列
    /// 表接口的分页——宿主能决定的是拉多少、怎么排
    private func widenPool() async {
        guard !poolWidened else { return }
        poolWidened = true
        var pulled = 0
        while hasMore, pulled < 3 {
            let next = page + 1
            guard let result = try? await provider.catalogPage(
                page: next, category: categoryId
            ) else { break }
            var seen = Set(items.map(\.id))
            let fresh = result.items.filter {
                seen.insert($0.id).inserted
            }
            items.append(contentsOf: fresh)
            page = next
            hasMore = result.hasMore
            pulled += 1
        }
        if pulled > 0 {
            reorderUpcoming()
            prefetchNextAndMaybeLoadMore()
        }
    }

    /// 重排未播尾部（修复轮 29）：当前条及之前不动，
    /// 之后的部分未看打乱在前、已看打乱在后——与冷
    /// 启动 freshOrder 同口径，扩池后每次打开的后续
    /// 顺序仍是新的。2.2.14 根因 2②/根因 3 配套：
    /// 紧邻两条（index+1、index+2）钉住不参与重排
    /// ——它们正是影子预开的覆盖面，旧版整体洗牌把
    /// 「下一条」换人、已在预热的影子同秒被释放
    /// （日记 4/4 次冷启动成对出现），钉住后影子不
    /// 被扩池重排杀掉
    private func reorderUpcoming() {
        guard let index = activeIndex,
              items.count > index + 1 else { return }
        let head = Array(items[...index])
        let rest = Array(items[(index + 1)...])
        let pinned = Array(rest.prefix(2))
        let tail = Array(rest.dropFirst(pinned.count))
        let seen = FeedSeenStore.seenIDs()
        let unseen = tail.filter { !seen.contains($0.id) }.shuffled()
        let watched = tail.filter { seen.contains($0.id) }.shuffled()
        items = head + pinned + unseen + watched
        DiaryStore.shared.add(
            "推荐流扩池重排：共 \(items.count) 条，"
                + "未看 \(unseen.count) 条排在前面"
                + "（紧邻 \(pinned.count) 条钉住不换）"
        )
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
    /// 紧邻当前条的下一条（修复轮 25）：为真时提前
    /// 装载引擎待命（预热），滑到即播
    let isNext: Bool
    /// 当前条的下下条（2.2.14，根因 3）：影子预开
    /// 覆盖面扩到 +2，与 +1 同口径预开到首帧冻住
    let isNextNext: Bool
    /// 影子候选位（2.2.14，根因 3）：+1/+2 任一成
    /// 立即是影子预开的覆盖面——预热的发起、守门、
    /// 释放统一认它，不再只认 isNext。+2 滑成 +1
    /// 时本值不变（同一次候选期），影子不重开不释
    /// 放、继续待命；候选位丢失（被滑过/滑回）才
    /// 走既有释放口径
    private var isUpcoming: Bool { isNext || isNextNext }
    let detailCache: FeedDetailCache
    let resolveCache: FeedResolveCache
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
    /// 画面区点按暂停/播放的中央闪现图标（修复轮 28）
    @State private var flashSymbol: String?
    @State private var flashGeneration = 0
    @State private var showPlayer = false
    @State private var fullRequest: PlaybackRequest?
    /// 全屏延迟取址（修复轮 26）：openFullScreen 存、
    /// 播放页页内执行
    @State private var pendingFullResolve: (() async -> PlaybackRequest?)?
    /// 激活代次（修复轮 18）：每次新激活自增，滑走
    /// 也自增；在途的旧激活在每个 await 后核对代次，
    /// 过期就无声收手、不许碰新激活的状态
    @State private var activationGeneration = 0
    /// 延迟关停（修复轮 18）：条目消失先只暂停，关停
    /// 排到 2 秒后且可被重新出现取消——见 onDisappear
    @State private var pendingShutdown: Task<Void, Never>?
    /// 引擎预热进行中（修复轮 25）：下一条提前装载
    /// 与正式激活共用 attemptActivation，靠本标记与
    /// 激活代次防叠加
    @State private var preheating = false
    /// 预热任务句柄（修复轮 29）：激活时若预热在途，
    /// 先等它落地再决策，不再整段重启作废预热
    @State private var preheatTask: Task<Void, Never>?
    /// 影子预开（2.2.6 线 1）：本条正以「下一条影子」
    /// 身份待命——装载仍走预热路（autoplay: false），
    /// 在它之上补齐预热缺的四件事：开流前先静音、首
    /// 帧一到即冻结暂停、待命期间不写历史/不连播、
    /// 接管与释放都落日记量化。shadowEngaged = 影子
    /// 身份成立（预热已发起、未接管未释放）；
    /// shadowReady = 首帧已到并冻结；shadowGeneration
    /// 作废旧的首帧轮询；becameActiveAt 记成为当前
    /// 条的时刻、供接管日记量切换等待
    @State private var shadowEngaged = false
    @State private var shadowReady = false
    @State private var shadowGeneration = 0
    @State private var shadowWaitTask: Task<Void, Never>?
    /// 影子失败自愈（2.2.6 线 4）：打开失败释放后本
    /// 条仍是下一条时，退避 2 秒重预开一次。
    /// shadowRetryTask 是待重试任务句柄（接管 / 离场
    /// / 被滑过 / 内存警告一律取消）；
    /// shadowRetryUsedForID 记已用掉这次重试的条目
    /// 身份——同一相邻期内只重试一次，条目身份变
    /// 化或相邻期结束（不再是下一条）即清零
    @State private var shadowRetryTask: Task<Void, Never>?
    @State private var shadowRetryUsedForID: String?
    @State private var becameActiveAt: Date?
    /// 盖图撤除状态（修复轮 37）：过渡盖图（上一条
    /// 末帧/本条封面）改绑首帧上屏证据撤除、不再绑
    /// phase == .ready——ready 只说明条目可播，帧可
    /// 能还没上屏，盖图先撤会闪黑、后撤又卡一下。
    /// coverWaitGeneration 作废旧轮询，coverShownAt
    /// 记盖图起始时刻供撤除日记算耗时
    @State private var coverLifted = false
    @State private var coverWaitGeneration = 0
    @State private var coverShownAt: Date?
    /// 氛围填充采样帧（修复轮 36）：横屏内容在播时
    /// 每 4 秒经软件内核采样一帧当前画面，作上下留
    /// 边的模糊背景；无帧时氛围层用封面图兜底
    @State private var ambientFrame: UIImage?

    init(
        item: DramaItem, provider: ModuleProvider,
        isActive: Bool, isNext: Bool, isNextNext: Bool,
        detailCache: FeedDetailCache,
        resolveCache: FeedResolveCache,
        gate: FeedPlaybackGate, cellSize: CGSize
    ) {
        self.item = item
        self.provider = provider
        self.isActive = isActive
        self.isNext = isNext
        self.isNextNext = isNextNext
        self.detailCache = detailCache
        self.resolveCache = resolveCache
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

    /// 当前内容实测尺寸（按活动内核取，与 feedFit 同源）
    private var contentSize: CGSize {
        engine.activeKernel == .software
            ? engine.softwarePresentationSize
            : engine.presentationSize
    }

    /// 横屏内容（修复轮 36）：画面在竖屏条目里上下
    /// 留边，需要氛围填充
    private var isLandscapeContent: Bool {
        contentSize.height > 0
            && contentSize.width > contentSize.height
    }

    /// 氛围采样开关（修复轮 36）：当前条、软件内核、
    /// 横屏、已就绪且在播时才采样当前帧喂氛围层
    private var ambientSamplingActive: Bool {
        isActive && !gate.suspended
            && engine.activeKernel == .software
            && engine.phase == .ready
            && engine.isPlaying
            && isLandscapeContent
    }

    /// 氛围填充层（修复轮 36，用户点名）：正在播的
    /// 画面本身放大 + 高斯模糊 + 压暗作背景——取材
    /// 于内容本身、与画面同色系，没有封面原图填充
    /// 的拼缝与切脸；采不到帧（刚开播 / 系统内核）
    /// 时用封面图同款模糊压暗兜底。放大 1.25 倍是
    /// 为盖住高斯模糊的边缘透光，压暗让中间的清晰
    /// 画面跳出来
    private var ambientBackground: some View {
        ZStack {
            Group {
                if let ambientFrame {
                    Image(uiImage: ambientFrame)
                        .resizable()
                        .scaledToFill()
                } else if !item.coverURL.isEmpty {
                    CoverImageView(
                        url: URL(string: item.coverURL),
                        maxPixelSize: 360
                    )
                } else {
                    Color.black
                }
            }
            .frame(width: cellSize.width, height: cellSize.height)
            .scaleEffect(1.25)
            .blur(radius: 34)
            .clipped()
            Color.black.opacity(0.38)
        }
        .frame(width: cellSize.width, height: cellSize.height)
        .clipped()
        .allowsHitTesting(false)
    }

    /// 上一条末帧定格（修复轮 36）：经闸门交接来的
    /// 上一条最后一帧，本条首帧就绪前作过渡打底；
    /// 是否使用由调用点的条件把关（当前条、未就绪、
    /// 交接帧存在且不是本条自己的），这里只管渲染
    private var handoffCover: some View {
        Group {
            if let frame = gate.handoffFrame {
                Image(uiImage: frame)
                    .resizable()
                    .scaledToFill()
                    .frame(
                        width: cellSize.width,
                        height: cellSize.height
                    )
                    .clipped()
            }
        }
        .allowsHitTesting(false)
    }

    var body: some View {
        ZStack {
            Color.black
            // 打底画面：刚滑入且自身首帧未上屏时，先用
            // 上一条的末帧定格（经闸门交接，修复轮 36）
            // 顶替——切换瞬间不再整屏跳回封面海报；没
            // 有交接帧（冷启动首条 / 系统内核条目采不
            // 到帧）时用封面打底：解析中/失败时就是占
            // 位画面。撤除时机绑首帧证据（修复轮 37，
            // 见 coverLifted），不再绑 phase == .ready
            if isActive, !coverLifted,
               engine.phase != .failed,
               gate.handoffFrame != nil,
               gate.handoffSourceId != item.id {
                handoffCover
            } else if !item.coverURL.isEmpty {
                CoverImageView(
                    url: URL(string: item.coverURL), maxPixelSize: 720
                )
                // 封面按条目尺寸钉死（修复轮 20）：不再用
                // maxWidth/.infinity 吃协商尺寸
                .frame(width: cellSize.width, height: cellSize.height)
                .clipped()
                .coverBlur(source: provider.manifest.id, explore: true)
            }
            // 横屏氛围填充（修复轮 36）：横屏内容的上下
            // 留边改垫氛围层（当前画面放大模糊压暗，见
            // ambientBackground），不再露封面原图
            if isLandscapeContent {
                ambientBackground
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
            // 出画前占位（修复轮 23）：播放表面在首帧
            // 前是纯黑，首帧上屏前把占位盖在表面之上，
            // 出画后撤掉——切换/首开不再先闪一段黑屏。
            // 失败态也保持占位（phase == .failed 时盖图
            // 不撤，见 armFirstFrameWait）。撤除时机绑
            // 首帧证据（修复轮 37）：旧版绑 phase ==
            // .ready，ready 只说明条目可播、帧未必已上
            // 屏，盖图在 ready 当刻撤除后还要等帧，形成
            // 「封面在下一条开始时卡一下」
            // 占位取材（修复轮 36）：横屏用氛围层（与
            // 就绪后的留边填充一致、不跳变）；竖屏用
            // 上一条末帧定格顶替封面；都没有才用封面
            if started, !coverLifted {
                if isLandscapeContent {
                    ambientBackground
                } else if isActive, engine.phase != .failed,
                          gate.handoffFrame != nil,
                          gate.handoffSourceId != item.id {
                    handoffCover
                } else if !item.coverURL.isEmpty {
                    CoverImageView(
                        url: URL(string: item.coverURL),
                        maxPixelSize: 720
                    )
                    .frame(width: cellSize.width, height: cellSize.height)
                    .clipped()
                    .coverBlur(source: provider.manifest.id, explore: true)
                    .allowsHitTesting(false)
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
                .frame(height: 160)
            }
            .allowsHitTesting(false)
            // 信息区（修复轮 29，用户 22:20 定）：简介
            // 整段删掉；剧名+集数+状态+箭头合并成一个
            // 玻璃胶囊控件，点它进全屏，其余区域点按
            // 只暂停/播放。剧名过长在控件内横向滚动
            // （跑马灯）。命中只落在胶囊本身（content
            // Shape 钉死），所见即所触、不留隐形热区
            VStack(alignment: .leading, spacing: 6) {
                Spacer()
                HStack(spacing: 8) {
                    MarqueeText(
                        text: drama.title, font: .headline,
                        maxWidth: infoColumnWidth - 78
                    )
                    .foregroundStyle(.white)
                    if let label = currentEpisodeLabel {
                        Text("第 \(label) 集")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    } else if drama.totalEpisodes > 0 {
                        Text("共 \(drama.totalEpisodes) 集")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    if resolving {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else if failed {
                        Text("打开失败，重试")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.white.opacity(0.22), in: Capsule())
                .contentShape(Capsule())
                .onTapGesture { handleInfoTap() }
            }
            // 宽度钉死条目宽、横向内边距收进宽度内（修复
            // 轮 20）：旧版 frame(maxWidth:.infinity) 吃了
            // 被表面撑大的协商宽、padding 还加在 frame
            // 外侧，文字按 ≈540 宽排版后居中裁切——剧名
            // 只剩末字、简介两行左右出界（2.0.3 图 1 量
            // 图：简介每行实排 42 字以上，屏内应为 30 字）
            // 修复轮 28：不再整区关命中——Spacer 不吃
            // 手势、自动放行到条目点按（暂停/播放），
            // 只有信息行矩形进全屏
            .padding(.horizontal, 16)
            .frame(width: cellSize.width, alignment: .leading)
            .padding(.bottom, feedBottomInset)
            if let flashSymbol {
                Image(systemName: flashSymbol)
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .padding(20)
                    .background(.black.opacity(0.35), in: Circle())
                    .frame(width: cellSize.width, height: cellSize.height)
                    .allowsHitTesting(false)
            }
            if openingFull {
                ProgressView()
                    .tint(.white)
                    .padding(14)
                    .background(.black.opacity(0.45), in: Circle())
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { handleSurfaceTap() }
        .onAppear {
            // 重新出现先撤销待关停（修复轮 18）：布局
            // 抖动造成的瞬时消失不许再把引擎关死
            pendingShutdown?.cancel()
            pendingShutdown = nil
            if isActive, !gate.suspended {
                Task { await activateIfNeeded() }
            }
            // 建视图时就已是影子候选位（修复轮 25 /
            // 2.2.14 根因 3：+1 或 +2）：直接预热
            if isUpcoming {
                // 新相邻期（2.2.6 线 4）：影子重试计数清零
                shadowRetryUsedForID = nil
                startPreheat()
            }
        }
        .onChange(of: isUpcoming) { _, upcoming in
            // 刚成为影子候选位（修复轮 25 / 2.2.14 根
            // 因 3：+1 或 +2）：开始引擎预热
            if upcoming {
                // 新相邻期（2.2.6 线 4）：影子重试计数清零
                shadowRetryUsedForID = nil
                startPreheat()
            } else if !isActive {
                // 影子自愈取消（2.2.6 线 4）：相邻期结
                // 束——待重试作废、重试计数清零（接管路
                // 径 isActive 为真不在此列，由
                // activateIfNeeded 开头取消）
                cancelShadowRetry()
                shadowRetryUsedForID = nil
                if preheating {
                    // 被快滑越过（修复轮 37）：还没轮到就已
                    // 不是下一条——在途预热继续装载只会和
                    // 落点条的取址/开流抢带宽与 CPU，当场
                    // 取消；代次自增让已在 await 中的预热在
                    // 下一个守门处收手、不落装载。正被激活
                    // 接管的预热（isActive 为真）不在此列，
                    // 那条路由 activateIfNeeded 等它落地
                    preheatTask?.cancel()
                    preheatTask = nil
                    preheating = false
                    activationGeneration += 1
                    DiaryStore.shared.add(
                        "推荐流预热取消：《\(item.title)》已被滑过，"
                            + "停预热省资源"
                    )
                }
                // 影子释放（2.2.6 线 1）：预热已落地成影
                // 子的同样在此释放——待命引擎不许跟着
                // 被跳过的条目继续占位（全场只许当前条
                // + 紧邻两条影子存活，2.2.14 根因 3）
                if shadowEngaged {
                    releaseShadow(reason: "已被滑过")
                }
            }
        }
        .onChange(of: isActive) { _, active in
            if active {
                // 接管量化起点（2.2.6 线 1）：成为当前
                // 条的这一刻记下，影子接管日记据此算
                // 「滑过去多久画面动起来」
                becameActiveAt = Date()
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
                // 末帧交接（修复轮 36）：暂停前先把当
                // 前帧定格存进闸门，给滑入的新条作过
                // 渡打底
                captureHandoffFrame()
                engine.pause()
                // 旧条资源释放（修复轮 37）：pause 即停
                // 软件内核解码推进 / 系统内核的继续取
                // 流缓冲（馈流前向缓冲只有 5 秒、填满
                // 即停）。引擎对象与已装载内容保留——
                // 滑回来要直接续放；shutdown 与
                // kernelStop 都是终局拆除（引擎一次性
                // 关停 / 表面即时拆解），滑走当刻用会
                // 把滑回路径打成冷启动，故只留给
                // onDisappear 的 2 秒兜底
                DiaryStore.shared.add(
                    "推荐流旧条释放：《\(item.title)》已暂停，"
                        + "停取流与解码推进（引擎保留待滑回）"
                )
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
            } else if isUpcoming {
                // 补预热（修复轮 36）：成为影子候选位时
                // 若正挂起，startPreheat 被挂起守门挡
                // 下、之后无人再触发；闸门恢复时在这里
                // 补上（2.2.14 根因 3：候选位含 +2）
                startPreheat()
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
            // 影子释放（2.2.6 线 1）：条目离场（离开推
            // 荐流 / 被片单移除 / 视图回收）先释放影子
            // 身份，下面的暂停与延迟关停照旧兜底引擎本体
            // 影子自愈取消（2.2.6 线 4）：待重试一并作废
            cancelShadowRetry()
            if shadowEngaged {
                releaseShadow(reason: "条目离场")
            }
            engine.pause()
            // 打开播放页时作废还在加载中的装载（2.2.11）：
            // pause 只停内核，不停恢复链——#23 实证：
            // 推荐流引擎在用户进播放页后链照跑，75 秒
            // 后落失败页，而用户正在看另一集正常播放。
            // 只限 phase == .loading（链可能活着、首帧
            // 未到）：已在播的装载链已闲置，照旧只暂停、
            // 回来即时续播，不改正常回路。影子已接时上
            // 面 releaseShadow 已作废过（幂等，重复调
            // 用直接返回）。滚动回收仍走下面 2 秒延迟
            // 关停，回来整段重来
            if showPlayer, engine.phase == .loading {
                engine.retireCurrentLoad(reason: "打开播放页")
            }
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
                PlayerPage(
                    request: fullRequest, session: session,
                    initialResolve: pendingFullResolve
                )
            } else {
                // 兜底（修复轮 34，同历史页轮 16 口径）：
                // 请求没备好时不留空白盖，给关闭出口，
                // 不让用户对着白屏只能强退
                ContentUnavailableView {
                    Label("没能打开播放", systemImage: "play.slash")
                } description: {
                    Text("播放地址没有准备好，请关闭后重试。")
                } actions: {
                    Button("关闭") { showPlayer = false }
                }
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
        .onReceive(
            NotificationCenter.default.publisher(
                for: UIApplication.didReceiveMemoryWarningNotification
            )
        ) { _ in
            // 影子释放（2.2.6 线 1）：内存警告先放待命
            // 的影子——它是最该让位的可再生资源（滑到
            // 时重新预开即可），正式播放条与已滑走的
            // 保留条都不在此动
            // 影子自愈取消（2.2.6 线 4）：内存压力下待
            // 重试同样让位，不等它到点再去抢资源
            cancelShadowRetry()
            if shadowEngaged {
                releaseShadow(reason: "内存警告")
            }
        }
        .task(id: ambientSamplingActive) {
            // 氛围帧采样（修复轮 36）：开关合上期间每
            // 4 秒经软件内核控制面采一帧当前画面喂氛
            // 围层；开关断开（滑走/暂停/切内核/内容转
            // 竖屏）时任务随 id 变化自动取消
            guard ambientSamplingActive else { return }
            while !Task.isCancelled {
                if let cgImage = await engine.softwareControl?
                    .kernelSnapshot() {
                    ambientFrame = UIImage(cgImage: cgImage)
                }
                try? await Task.sleep(
                    nanoseconds: 4_000_000_000
                )
            }
        }
    }

    private var currentEpisodeLabel: String? {
        guard let session,
              chapters.indices.contains(session.index) else { return nil }
        return chapters[session.index].episodeLabel
    }

    /// 信息区左列可用宽（修复轮 28）：整宽减左右
    /// 边距 32、箭头圆 30 与中间距 10
    private var infoColumnWidth: CGFloat {
        max(80, cellSize.width - 72)
    }

    /// 信息区点按（修复轮 28）：唯一的进全屏入口；
    /// 失败态点按先重试激活
    private func handleInfoTap() {
        if failed {
            started = false
            Task { await activateIfNeeded() }
            return
        }
        guard started, session != nil, !openingFull else { return }
        openFullScreen()
    }

    /// 画面区点按（修复轮 28）：只暂停/播放，中央
    /// 闪现对应图标；失败态点按重试激活
    private func handleSurfaceTap() {
        if failed {
            started = false
            Task { await activateIfNeeded() }
            return
        }
        guard started, session != nil else { return }
        let wasPlaying = engine.isPlaying
        engine.togglePlayPause()
        flashGeneration += 1
        let generation = flashGeneration
        withAnimation(.easeOut(duration: 0.15)) {
            flashSymbol = wasPlaying ? "pause.fill" : "play.fill"
        }
        Task {
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard generation == flashGeneration else { return }
            withAnimation(.easeIn(duration: 0.25)) {
                flashSymbol = nil
            }
        }
    }

    /// 末帧交接（修复轮 36）：本条在播且是软件内核
    /// 时，把当前帧定格存进闸门，滑入的新条在自身
    /// 首帧上屏前拿它作过渡打底。系统内核没有公开
    /// 快照 API（kernelSnapshot 只在软件内核控制协
    /// 议上），采不到就不交接、新条保持封面打底。
    /// 采样是异步任务、与随后的暂停并行：暂停不清
    /// 已渲染帧，采到的仍是最后画面
    /// 晚到处理（修复轮 37）：快照晚到时若新条盖图
    /// 还没撤（首帧未上屏），存入闸门即被它的盖图
    /// 层实时取用、构成补交接；若快滑下已有更新的
    /// 快照存入（捕获时刻更晚），旧帧不许倒灌覆
    /// 盖，按捕获时刻比序丢弃
    private func captureHandoffFrame() {
        guard started, engine.phase == .ready,
              engine.activeKernel == .software,
              let control = engine.softwareControl
        else { return }
        let sourceId = item.id
        let title = item.title
        let capturedAt = Date()
        Task {
            if let cgImage = await control.kernelSnapshot() {
                guard capturedAt >= gate.handoffCapturedAt
                else {
                    DiaryStore.shared.add(
                        "推荐流末帧交接：《\(title)》快照晚到"
                            + "且已有更新交接帧，丢弃"
                    )
                    return
                }
                gate.handoffFrame = UIImage(cgImage: cgImage)
                gate.handoffSourceId = sourceId
                gate.handoffCapturedAt = capturedAt
                DiaryStore.shared.add(
                    "推荐流末帧交接：《\(title)》末帧已存闸门作切条过渡"
                )
            }
        }
    }

    /// 首帧上屏证据（修复轮 37）：软件内核查渲染视
    /// 图真拿到过解码帧（与播放页 dismissCardOn
    /// FirstFrame 同一口径）；系统内核没有对 cell
    /// 开放的图层句柄，取引擎已发布的「就绪 + 在
    /// 播」组合——timeControlStatus 落到 playing 时
    /// 帧已进渲染管线，是 cell 可见信号里最可靠的
    private func firstFrameEvidence() -> Bool {
        if engine.activeKernel == .software {
            return engine.softwareControl?
                .kernelHasRenderedFrame() ?? false
        }
        return engine.phase == .ready && engine.isPlaying
    }

    /// 等首帧证据撤盖图（修复轮 37，参照播放页
    /// dismissCardOnFirstFrame）：150 毫秒一拍轮询，
    /// 非失败态累计等满约 4 秒仍无证据就兜底撤除
    /// （防个别流不出首帧信号时永盖）；失败态不计
    /// 等待、保持盖图（交接帧已在盖图层按 .failed
    /// 即时撤下、留本条封面作失败占位），轮询总长
    /// 自行收手防泄漏。撤除记一行带耗时的日记。
    /// 2.2.7 后修：未装载态（.idle）同样不计等待——
    /// 激活在取址后被闸门挂起 defer 时 engine.load
    /// 根本没发、引擎停在 .idle，旧版照样把 4 秒预
    /// 算耗光走超时兜底（真机三条连着 4.1 秒撤盖、
    /// 全程零内核日记即此形态）；预算只许在装载真
    /// 正在途（.loading/.ready）时消耗，轮询耗尽时
    /// 仍未装载就不撤盖——闸门恢复后的重入激活会
    /// 重新武装本等待（整段激活与续放分支各有一处
    /// 武装点，coverLifted 仍为假、守门都放行）
    private func armFirstFrameWait() {
        guard started, !coverLifted else { return }
        coverWaitGeneration += 1
        let generation = coverWaitGeneration
        if coverShownAt == nil { coverShownAt = Date() }
        let title = item.title
        Task {
            var waited: TimeInterval = 0
            for _ in 0..<200 {
                guard generation == coverWaitGeneration,
                      !coverLifted else { return }
                if firstFrameEvidence() { break }
                if engine.phase == .failed || engine.phase == .idle {
                    try? await Task.sleep(
                        nanoseconds: 300_000_000
                    )
                    continue
                }
                try? await Task.sleep(
                    nanoseconds: 150_000_000
                )
                waited += 0.15
                if waited >= 4.0 { break }
            }
            guard generation == coverWaitGeneration,
                  !coverLifted,
                  engine.phase != .failed,
                  engine.phase != .idle else { return }
            let hadEvidence = firstFrameEvidence()
            coverLifted = true
            let elapsed = coverShownAt.map {
                Int(Date().timeIntervalSince($0) * 1000)
            } ?? 0
            DiaryStore.shared.add(
                "推荐流首帧撤盖：《\(title)》"
                    + "（\(hadEvidence ? "首帧证据到手" : "超时兜底撤盖")，"
                    + "盖图共 \(elapsed) 毫秒）"
            )
            coverShownAt = nil
        }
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
        // 影子自愈取消（2.2.6 线 4）：正式激活开始 =
        // 接管，待重试作废——激活路径自己会处理失败
        // 态整段重来，不需要影子再补一发
        cancelShadowRetry()
        // 预热在途先等它落地（修复轮 29）：旧版在预热
        // 还在拉详情/取址时就整段重启、代次自增把在
        // 途预热作废、取址白做一遍——快滑时几乎每条
        // 都撞上，画面长时间停在封面。等预热跑完，
        // 下方按引擎实际状态决策：已装载待命的直接
        // play()，预热失败已复位 started 的照常整段
        // 激活，不再有重复劳动
        if let preheatTask {
            await preheatTask.value
            self.preheatTask = nil
        }
        if started {
            // 已有激活在途：它会把流程走完，不叠第二份
            if activating { return }
            if engine.phase == .idle || engine.phase == .failed
                || engine.isCurrentLoadRetired {
                // 引擎已关停过、上次装载落进失败态、或
                // 装载已在打开播放页时作废（2.2.11）：
                // 只 play() 是空转（作废的装载 resume
                // 后失败会被静默丢掉），整段重新激活
                // （修复轮 23：旧版对 .failed 只跳过
                // play 就返回，条目永远停在失败画面没
                // 人重试）
                if engine.phase == .failed {
                    DiaryStore.shared.add(
                        "推荐流：《\(item.title)》引擎处于失败态，整段重新激活"
                    )
                } else if engine.isCurrentLoadRetired {
                    DiaryStore.shared.add(
                        "推荐流：《\(item.title)》装载已作废，整段重新激活"
                    )
                }
                started = false
            } else {
                // 影子接管（2.2.6 线 1）：本条是以下一条
                // 影子身份装载待命的，接管 = 摘影子身份、
                // 恢复声音、照旧对齐历史后续播，不重新
                // 取址/装载；影子首帧已就绪且集数没被历
                // 史对齐改动时，再记一行带等待毫秒的接
                // 管日记
                let takingOverShadow = shadowEngaged
                let shadowWasReady = shadowReady
                if takingOverShadow {
                    shadowEngaged = false
                    shadowReady = false
                    shadowWaitTask?.cancel()
                    shadowWaitTask = nil
                    engine.player.isMuted = false
                    engine.softwareControl?.kernelSetMuted(false)
                }
                let indexBeforeSync = session?.index
                syncFromHistory()
                // 盖图未撤时补上首帧等待（修复轮 37）：
                // 预热装载 / 挂起恢复走的都是这条续放
                // 路，整段激活的武装点覆盖不到
                if !coverLifted { armFirstFrameWait() }
                engine.play()
                if takingOverShadow, shadowWasReady,
                   session?.index == indexBeforeSync {
                    logShadowTakeover()
                }
                return
            }
        }
        guard !activating else { return }
        activating = true
        // 影子身份清理（2.2.6 线 1）：走到整段激活，说
        // 明影子没赶上（没就绪就被滑到 / 打开失败后重
        // 试）——摘掉影子标记并恢复声音，走既有正常
        // 路径，不记释放（影子从未真正待命，或已由失
        // 败分支记过账）
        if shadowEngaged {
            shadowEngaged = false
            shadowReady = false
            shadowWaitTask?.cancel()
            shadowWaitTask = nil
            engine.player.isMuted = false
            engine.softwareControl?.kernelSetMuted(false)
        }
        activationGeneration += 1
        let generation = activationGeneration
        started = true
        failed = false
        resolving = true
        // 盖图按本次装载重新武装（修复轮 37）：从这
        // 一刻起计盖图耗时，等首帧证据撤除
        coverLifted = false
        coverShownAt = Date()
        armFirstFrameWait()
        defer {
            if generation == activationGeneration {
                resolving = false
                activating = false
            }
        }
        PlaybackEngine.configureAudioSession()
        // 首开自动重试（修复轮 23）：首开失败多是 CDN
        // 节点运气（403 按集独立，新开一集重新抽一次
        // 节点）——退避 1/2/4 秒、共 4 次尝试，每次都
        // 重新走详情/取址换运气；用尽才置 failed 亮
        // 「打开失败」UI，不让用户手点。滑走（代次变
        // 化）即停，不给已离开的条目续命
        let maxAttempts = 4
        let backoffs: [UInt64] = [
            1_000_000_000, 2_000_000_000, 4_000_000_000
        ]
        for attempt in 1...maxAttempts {
            if attempt > 1 {
                try? await Task.sleep(
                    nanoseconds: backoffs[attempt - 2]
                )
                guard generation == activationGeneration
                else { return }
                DiaryStore.shared.add(
                    "推荐流激活重试：《\(item.title)》"
                        + "第 \(attempt) 次尝试"
                )
            }
            let outcome = await attemptActivation(
                generation: generation, autoplay: true
            )
            switch outcome {
            case .loaded, .deferred:
                return
            case .failed:
                guard generation == activationGeneration
                else { return }
                if attempt == maxAttempts {
                    DiaryStore.shared.add(
                        "推荐流激活失败：《\(item.title)》"
                            + "自动重试 \(maxAttempts) 次用尽，显示失败"
                    )
                    failed = true
                    started = false
                }
            }
        }
    }

    private enum ActivationOutcome {
        case loaded
        case deferred
        case failed
    }

    /// 一次完整的激活尝试（修复轮 23 从
    /// activateIfNeeded 拆出，供自动重试循环复用）：
    /// 拉详情 → 组装会话 → 取址（预解析缓存优先）→
    /// 装载。deferred = 代次已过期或当前被挂起，不算
    /// 失败、不消耗重试
    private func attemptActivation(
        generation: Int, autoplay: Bool
    ) async -> ActivationOutcome {
        DiaryStore.shared.add("推荐流激活开始：《\(item.title)》拉详情")
        guard let detail = await detailCache.detail(
            for: item, provider: provider
        ), !detail.chapters.isEmpty else {
            DiaryStore.shared.add(
                "推荐流激活失败：《\(item.title)》详情为空或拉取失败"
            )
            return .failed
        }
        guard generation == activationGeneration else { return .deferred }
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
        // 预解析复用（修复轮 23）：命中新鲜缓存（集号
        // 一致）直接装载，省掉整段取址等待；有在途预
        // 解析就等它落地（同一条任务，不重复取址）
        var request = resolveCache.take(item: item, index: index)
        if request == nil {
            await resolveCache.awaitInFlight(id: item.id)
            guard generation == activationGeneration
            else { return .deferred }
            request = resolveCache.take(item: item, index: index)
        }
        if let request {
            DiaryStore.shared.add(
                "推荐流激活：《\(drama.title)》命中预解析缓存，跳过取址"
            )
            // 取址期间被挂起（切标签/进后台）：不装载，
            // 留 started + idle，闸门恢复时重入会整段重来
            guard !gate.suspended else {
                DiaryStore.shared.add(
                    "推荐流激活：《\(drama.title)》已取址但当前被挂起，暂不装载"
                )
                return .deferred
            }
            engine.load(effectiveRequest(request), autoplay: autoplay)
            return .loaded
        }
        DiaryStore.shared.add(
            "推荐流激活：《\(drama.title)》详情到手（共 \(chapters.count) 集，播第 \(index + 1) 集），开始取址"
        )
        guard let resolved = await StationPlaybackFactory.resolveRequest(
            provider: provider, drama: drama, chapters: chapters,
            index: index, startPosition: start, session: newSession
        ) else {
            DiaryStore.shared.add(
                "推荐流激活失败：《\(drama.title)》取址失败：\(newSession.lastError ?? "未知")"
            )
            return .failed
        }
        guard generation == activationGeneration else { return .deferred }
        guard !gate.suspended else {
            DiaryStore.shared.add(
                "推荐流激活：《\(drama.title)》已取址但当前被挂起，暂不装载"
            )
            return .deferred
        }
        DiaryStore.shared.add(
            "推荐流激活：《\(drama.title)》已取址，"
                + (autoplay ? "装载引擎开始播放" : "装载引擎预热待命")
        )
        engine.load(effectiveRequest(resolved), autoplay: autoplay)
        return .loaded
    }

    /// 影子候选位引擎预热（修复轮 25 / 2.2.14 根因
    /// 3：候选位 = 紧邻下一条 + 下下条）：成为候选位
    /// 后延迟 0.35 秒（让当前条先起播、不抢它的带
    /// 宽）走一遍完整装载但不发声播放——引擎把流
    /// 打开、缓冲垫好、首帧解出待命；用户滑到时激活
    /// 路径发现 started 已真、引擎不在 idle/failed，
    /// 直接 play() 续上，省掉取址+开流+等首帧的整
    /// 段串行等待（治「首页预览加载卡」）。失败静
    /// 默：不亮失败 UI，激活时照常自动重试。代次不
    /// 自增（借当前代次）：激活一旦开始（代次自
    /// 增），在途预热在下一个守门处自动收手，不会
    /// 双重装载
    private func startPreheat() {
        guard isUpcoming, !started, !preheating, !gate.suspended
        else { return }
        preheating = true
        // 影子预开（2.2.6 线 1）：在轮 25 预热之上立影
        // 子身份——开流前先把声音掐掉（系统内核直接静
        // 音它自己的 AVPlayer；软件内核表面 attach 时
        // 读的正是这个值，与播放页 startMuted 同口
        // 径），保证影子从第一帧起就静音。首帧到手后
        // 的冻结、待命期间的历史/连播隔离、接管量化
        // 分别在 watchShadowFirstFrame / wireEngine /
        // activateIfNeeded 落地
        shadowEngaged = true
        shadowReady = false
        shadowGeneration += 1
        let generation = shadowGeneration
        engine.player.isMuted = true
        preheatTask = Task {
            defer {
                preheating = false
                preheatTask = nil
            }
            // 修复轮 26：预热延迟 1 秒 → 0.35 秒——
            // 1 秒时快滑的用户每条都等不到预热落地、
            // 全程冷启动（2.0.9 真机「首页切换不流
            // 畅」）；0.35 秒仍给当前条留起播窗口
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard isUpcoming, !started, !gate.suspended else { return }
            DiaryStore.shared.add(
                "推荐流预热：《\(item.title)》提前装载待命"
            )
            started = true
            let outcome = await attemptActivation(
                generation: activationGeneration, autoplay: false
            )
            switch outcome {
            case .loaded:
                // 装载已发出：等首帧证据落地再冻结——
                // 软件内核 attach 是自动播放的，不冻会
                // 一路播下去（系统内核靠意图停着，冻
                // 结动作对它只是对齐）
                if shadowEngaged {
                    watchShadowFirstFrame(generation: generation)
                }
            case .failed:
                started = false
                DiaryStore.shared.add(
                    "推荐流预热：《\(item.title)》未成，留待激活时重试"
                )
                releaseShadow(reason: "打开失败")
            case .deferred:
                // 暂缓复位（2.2.14，根因 2①）：装载根
                // 本没发出（取址后撞闸门挂起 / 代次过
                // 期），旧版只 break——started 已置真、
                // shadowEngaged 仍挂着，闸门恢复时补预
                // 热钩子的 startPreheat 被 !started 守
                // 门挡死，影子成僵尸、滑到只能整段冷激
                // 活（冷启动三次全中此形态）。按
                // releaseShadow 同口径清干净（摘身份、
                // 复位 started/session、作废装载），闸
                // 门恢复时 startPreheat 才能真正重跑
                releaseShadow(
                    reason: gate.suspended ? "挂起暂缓" : "代次过期"
                )
            }
        }
    }

    /// 影子首帧证据（2.2.6 线 1）：软件内核查渲染视
    /// 图真拿到过解码帧；系统内核在影子态恒为暂停、
    /// firstFrameEvidence 的「在播」分量永远不成立，
    /// 改取引擎自己的就绪口径（installItem 以
    /// readyToPlay 为系统内核的首帧/上屏证据，同处
    /// 注释口径一致）
    private func shadowFirstFrameEvidence() -> Bool {
        if engine.activeKernel == .software {
            return engine.softwareControl?
                .kernelHasRenderedFrame() ?? false
        }
        return engine.phase == .ready
    }

    /// 等影子首帧（2.2.6 线 1）：150 毫秒一拍轮询，
    /// 证据到手即冻结；打开失败（phase 落 .failed）
    /// 当场释放；30 秒封顶——等不到就保持「影子未就
    /// 绪」，滑到时由 activateIfNeeded 走既有路径
    /// （续播/整段激活），不比现状慢。轮询凭影子代
    /// 次作废，释放/接管/新一轮预开都会让旧轮询收手
    private func watchShadowFirstFrame(generation: Int) {
        shadowWaitTask?.cancel()
        shadowWaitTask = Task {
            for _ in 0..<200 {
                guard shadowEngaged,
                      generation == shadowGeneration,
                      !Task.isCancelled else { return }
                if engine.phase == .failed {
                    releaseShadow(reason: "打开失败")
                    return
                }
                if shadowFirstFrameEvidence() {
                    freezeShadow()
                    return
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
    }

    /// 影子冻结（2.2.6 线 1）：首帧已在表面上，把播
    /// 放停在这一帧冻住——系统内核本就因 intentToPlay
    /// 为假停着，pause 只是对齐；软件内核 attach 时
    /// 是自动播放的，这一 pause 是它真停下来的唯一
    /// 一下，此后不再持续解码。暂停附带的进度回调
    /// 已在 wireEngine 处按影子身份隔离，不落历史
    private func freezeShadow() {
        engine.pause()
        engine.player.isMuted = true
        engine.softwareControl?.kernelSetMuted(true)
        shadowReady = true
        DiaryStore.shared.add(
            "推荐流影子预开：首帧就绪（《\(item.title)》）"
        )
    }

    /// 影子释放（2.2.6 线 1）：摘身份、停轮询、引擎
    /// 暂停后保留（与滑走条目同口径——shutdown 是一
    /// 次性终局关停，待命条目之后还要被激活/再预开，
    /// 不能用）；装载状态复位，下次激活整段重来。
    /// 全部释放路径（滑过 / 离场 / 打开失败 / 内存
    /// 警告）都经此一处落日记，不重复记账（身份已
    /// 摘时直接返回）
    private func releaseShadow(reason: String) {
        guard shadowEngaged else { return }
        shadowEngaged = false
        shadowReady = false
        shadowGeneration += 1
        shadowWaitTask?.cancel()
        shadowWaitTask = nil
        engine.pause()
        // 装载作废（2.2.9）：释放只是 pause + 摘身
        // 份，引擎的装载仍是其当前代次、phase 停在
        // .loading——首帧看门狗不会自己停，8 秒后开
        // 火走恢复链重装同一计划、再武装新看门狗，
        // 8 秒一轮自持（2.2.8 真机三连）。在此把装
        // 载正式作废（看门狗/恢复链随释放终止），下
        // 次激活整段重来时 load() 自会复位作废标记
        engine.retireCurrentLoad(reason: "推荐流影子释放：\(reason)")
        started = false
        session = nil
        DiaryStore.shared.add(
            "推荐流影子释放：\(reason)（《\(item.title)》）"
        )
        // 影子失败自愈（2.2.6 线 4）：打开失败且仍是
        // 下一条时安排一次退避重预开；其余释放原因一
        // 律作废待重试（与 scheduleShadowRetry 内的到
        // 点守门互为兜底）
        if reason == "打开失败" {
            scheduleShadowRetry()
        } else {
            cancelShadowRetry()
        }
    }

    /// 影子待重试作废（2.2.6 线 4）：接管 / 离场 /
    /// 被滑过 / 内存警告共用——任务取消后其代次守
    /// 门也随之失效，不会再碰任何状态
    private func cancelShadowRetry() {
        shadowRetryTask?.cancel()
        shadowRetryTask = nil
    }

    /// 影子重预开安排（2.2.6 线 4）：打开失败释放后
    /// 本条仍是影子候选位（2.2.14 根因 3：+1/+2）
    /// 才有意义——退避 2 秒后复用
    /// startPreheat 的影子流程重走一遍（状态机与日
    /// 记都走线 1 既有口径，不另起一套）。每条目每
    /// 轮相邻期最多一次：shadowRetryUsedForID 在安
    /// 排时即占用，重试再失败时 releaseShadow 仍会
    /// 走到这里、但计数已占用、不再续排；任务带影
    /// 子代次守门，期间的接管 / 再预开 / 释放都会让
    /// 它过期收手，到点时身份与状态再过一遍守门
    private func scheduleShadowRetry() {
        guard isUpcoming, !isActive, !gate.suspended else { return }
        guard shadowRetryUsedForID != item.id else { return }
        shadowRetryUsedForID = item.id
        shadowRetryTask?.cancel()
        let generation = shadowGeneration
        let title = item.title
        shadowRetryTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            shadowRetryTask = nil
            guard generation == shadowGeneration,
                  isUpcoming, !isActive, !started, !preheating,
                  !shadowEngaged, !gate.suspended else { return }
            DiaryStore.shared.add(
                "推荐流影子重预开：打开失败后重试（《\(title)》）"
            )
            startPreheat()
        }
    }

    /// 影子接管量化（2.2.6 线 1）：从成为当前条的时
    /// 刻起、等首帧证据真到手才落行——量的就是用户
    /// 眼睛能看到的「滑过去多久画面动起来」。证据 2
    /// 秒内等不到就不落行：那已经不是切换即播、是
    /// 普通慢开播，由首帧撤盖日记按原口径取证
    private func logShadowTakeover() {
        let since = becameActiveAt ?? Date()
        let title = item.title
        Task {
            for _ in 0..<40 {
                if firstFrameEvidence() { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard firstFrameEvidence() else { return }
            let waited = Int(Date().timeIntervalSince(since) * 1000)
            DiaryStore.shared.add(
                "推荐流影子接管：切换即播（等待 \(waited) 毫秒）"
                    + "（《\(title)》）"
            )
        }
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
            // 影子隔离（2.2.6 线 1）：待命期间的进度回
            // 调（软件内核冻结前的一小段、冻结 pause 的
            // 附带回调）不许落历史——接管后才算正式播放
            guard !shadowEngaged else { return }
            session.onProgress?(session, position, duration)
        }
        engine.onEnded = {
            // 影子隔离（2.2.6 线 1）：待命条目播完/到片
            // 尾不许在影子引擎里自己连播下一集
            guard settings.autoAdvance, !shadowEngaged else { return }
            Task { await advanceEpisode(session: session) }
        }
        engine.onOutroReached = {
            guard settings.autoAdvance, !shadowEngaged else { return }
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

    /// 点条目进全屏：会话共用同一个，进度与选集状态
    /// 无缝接续。延迟首播（修复轮 26）：旧版先在流内
    /// 等取址完才推页、点开先卡几秒；现占位先进页，
    /// 以流内当前集/当前进度重新取址在页内完成（签
    /// 名地址新鲜度与详情页点播同口径），取不到时播
    /// 放页出失败页、不再回流内弹「打开失败」
    private func openFullScreen() {
        guard let session else { return }
        engine.pause()
        let position = engine.currentTime
        let index = session.index
        fullRequest = PlaybackRequest(
            url: nil,
            title: drama.title,
            startPosition: position,
            sourceId: provider.manifest.id
        )
        pendingFullResolve = {
            await StationPlaybackFactory.resolveRequest(
                provider: provider, drama: drama, chapters: chapters,
                index: index, startPosition: position,
                session: session
            )
        }
        showPlayer = true
    }
}

/// 剧名跑马灯（修复轮 28）：文字宽于给定上限时
/// 左右往返滚动显示，短文字静止左对齐；文字宽
/// 度用 onGeometryChange 实测，不估算字宽
private struct MarqueeText: View {
    let text: String
    var font: Font
    var maxWidth: CGFloat

    @State private var textWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    private var overflow: CGFloat { max(0, textWidth - maxWidth) }

    var body: some View {
        ZStack(alignment: .leading) {
            Text(text)
                .font(font)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { _, width in
                    textWidth = width
                }
                .offset(x: -offset)
        }
        .frame(
            width: textWidth > 0 ? min(textWidth, maxWidth) : nil,
            alignment: .leading
        )
        .clipped()
        .onAppear { restartAnimation() }
        .onChange(of: overflow) { _, _ in restartAnimation() }
    }

    private func restartAnimation() {
        offset = 0
        let distance = overflow
        guard distance > 0 else { return }
        withAnimation(
            .linear(duration: Double(distance) / 28)
                .delay(1.1)
                .repeatForever(autoreverses: true)
        ) {
            offset = distance
        }
    }
}
