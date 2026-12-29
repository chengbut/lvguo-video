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
@MainActor
enum HomeCatalogCache {
    /// 进程内备忘：冷启动种子在 HomeView init 同步读
    /// 一次，之后 body 重算/刷新重读都命中备忘，不
    /// 反复读盘解析 JSON 卡首帧
    private static var memo: [String: Payload] = [:]

    struct Payload {
        var categories: [CatalogCategory]
        var selectedCategory: String
        var items: [DramaItem]
        var hasMore: Bool
        /// 条目已拉到的页码（网格首屏填满后落盘多页，
        /// 冷启动恢复页码，下一页不重拉已显示的页；
        /// 老缓存无此键按第 1 页）
        var page: Int = 1
    }

    private nonisolated static func fileURL(moduleId: String) -> URL {
        let safe = moduleId.map { character -> Character in
            character.isLetter || character.isNumber || character == "-"
                ? character : "_"
        }
        return AppData.directory.appendingPathComponent(
            "home-cache-\(String(safe)).json"
        )
    }

    /// 源更新/卸载后失效首页落盘缓存（备忘+文件）：
    /// 旧源分类/条目不许冷启动顶上新源再后台刷新
    /// 纠正（期间点旧分类取流必慢/必错）
    static func invalidate(moduleId: String) {
        memo[moduleId] = nil
        // deleteJSON 连 .bak 一起删（181 合并核
        // 验）：只删主文件 readJSON 回落 .bak
        // 把已失效的旧首页整表复活
        AppData.deleteJSON(fileURL(moduleId: moduleId))
    }

    /// 清缓存全清：备忘 + 全部 home-cache-*.json
    /// （含 .bak），冷启动不再顶旧首页
    static func clearAll() {
        memo = [:]
        let names = (try? FileManager.default
            .contentsOfDirectory(
                atPath: AppData.directory.path)) ?? []
        for name in names
        where name.hasPrefix("home-cache-")
            && name.hasSuffix(".json") {
            AppData.deleteJSON(
                AppData.directory
                    .appendingPathComponent(name))
        }
    }

    static func load(moduleId: String) -> Payload? {
        if let hit = memo[moduleId] { return hit }
        guard let dict = AppData.readJSONDictionary(fileURL(moduleId: moduleId)),
              let rawItems = dict["items"] as? [Any] else {
            return nil
        }
        let items = rawItems.compactMap { entry -> DramaItem? in
            guard let item = entry as? [String: Any] else { return nil }
            var drama = DramaItem(
                id: JSON.dictString(item["id"]),
                source: JSON.dictString(item["source"]),
                sourceId: JSON.dictString(item["sourceId"]),
                title: JSON.dictString(item["title"]),
                desc: JSON.dictString(item["desc"]),
                coverURL: JSON.dictString(item["coverURL"]),
                totalEpisodes: JSON.dictInt(item["totalEpisodes"])
            )
            // 短视频字段随缓存恢复：冷启动秒显右侧栏
            // 不空作者/计数，刷新到货再校准
            drama.author = JSON.dictString(item["author"])
            drama.authorAvatar =
                JSON.dictString(item["authorAvatar"])
            drama.authorSecUid =
                JSON.dictString(item["authorSecUid"])
            drama.authorUid = JSON.dictString(item["authorUid"])
            drama.caption = JSON.dictString(item["caption"])
            drama.awemeId = JSON.dictString(item["awemeId"])
            drama.likeCount = JSON.dictInt(item["likeCount"])
            drama.commentCount =
                JSON.dictInt(item["commentCount"])
            drama.collectCount =
                JSON.dictInt(item["collectCount"])
            drama.shareCount = JSON.dictInt(item["shareCount"])
            drama.liked = JSON.dictBool(item["liked"])
            drama.collected = JSON.dictBool(item["collected"])
            drama.followingAuthor =
                JSON.dictBool(item["followingAuthor"])
            drama.musicTitle = JSON.dictString(item["musicTitle"])
            drama.musicAuthor =
                JSON.dictString(item["musicAuthor"])
            drama.shareURL = JSON.dictString(item["shareURL"])
            // 内嵌梯子随缓存恢复（新鲜门在首播判定
            // 处把关，过期自动回落详情）
            if let chapter = item["previewChapter"]
                as? [String: Any] {
                drama.previewChapterData = try? JSONSerialization
                    .data(withJSONObject: chapter)
            }
            return drama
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
        let payload = Payload(
            categories: categories,
            selectedCategory: JSON.dictString(dict["selectedCategory"]),
            items: items,
            hasMore: JSON.dictBool(dict["hasMore"]),
            page: max(1, JSON.dictInt(dict["page"]))
        )
        memo[moduleId] = payload
        return payload
    }

    static func save(moduleId: String, payload: Payload) {
        memo[moduleId] = payload
        // 落盘挪后台：旧版在主线程同步序列化 + 写文件
        // （含 .bak 拷贝），首页第一页到货当刻正赶上
        // 渲染新条目，同步写盘直接卡一帧
        Task.detached(priority: .utility) {
            write(moduleId: moduleId, payload: payload)
        }
    }

    // nonisolated：save 的 detached 任务在后台调用，
    // 不能继承枚举的 @MainActor（CI 报错点）；只读
    // payload 值与 AppData 无隔离静态方法，安全
    private nonisolated static func write(
        moduleId: String, payload: Payload
    ) {
        let categoryDicts: [[String: Any]] =
            payload.categories.map {
                ["id": $0.id, "name": $0.name]
            }
        let itemDicts: [[String: Any]] =
            payload.items.map { item -> [String: Any] in
                var itemDict: [String: Any] = [:]
                itemDict["id"] = item.id
                itemDict["source"] = item.source
                itemDict["sourceId"] = item.sourceId
                itemDict["title"] = item.title
                itemDict["desc"] = item.desc
                itemDict["coverURL"] = item.coverURL
                itemDict["totalEpisodes"] = item.totalEpisodes
                itemDict["author"] = item.author
                itemDict["authorAvatar"] = item.authorAvatar
                itemDict["authorSecUid"] = item.authorSecUid
                itemDict["authorUid"] = item.authorUid
                itemDict["caption"] = item.caption
                itemDict["awemeId"] = item.awemeId
                itemDict["likeCount"] = item.likeCount
                itemDict["commentCount"] = item.commentCount
                itemDict["collectCount"] = item.collectCount
                itemDict["shareCount"] = item.shareCount
                itemDict["liked"] = item.liked
                itemDict["collected"] = item.collected
                itemDict["followingAuthor"] = item.followingAuthor
                itemDict["musicTitle"] = item.musicTitle
                itemDict["musicAuthor"] = item.musicAuthor
                itemDict["shareURL"] = item.shareURL
                if let data = item.previewChapterData,
                   let chapter = (try? JSONSerialization
                       .jsonObject(with: data))
                       as? [String: Any] {
                    itemDict["previewChapter"] = chapter
                }
                return itemDict
            }
        var dict: [String: Any] = [:]
        dict["categories"] = categoryDicts
        dict["selectedCategory"] = payload.selectedCategory
        dict["items"] = itemDicts
        dict["hasMore"] = payload.hasMore
        dict["page"] = payload.page
        dict["savedAt"] = AppData.isoString(Date())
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
        // preferredIndex/season（181 合并核验）：
        // 多季集号重复时取离历史下标最近的命中、
        // 源给季号先按季过滤，不无条件命中第一季
        // 不串集（build265，与详情页同口径）：
        // 历史下标处集号对得上才信其季号
        let preferredSeason =
            chapters.indices.contains(entry.episodeIndex)
            && HistoryResume.episodeNumber(
                fromLabel: chapters[entry.episodeIndex]
                    .episodeLabel) == episodeNumber
            ? chapters[entry.episodeIndex].season : 0
        return HistoryResume.chapterIndex(
            chapters: chapters, episodeNumber: episodeNumber,
            finished: entry.finished,
            preferredIndex: entry.episodeIndex,
            season: preferredSeason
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
              let chapterNumber = HistoryResume
                .episodeNumber(
                    fromLabel: chapters[index].episodeLabel),
              chapterNumber == entry.episodeNumber
        else { return 0 }
        return entry.position
    }

    /// 播放计划 → 播放请求（与详情页 requestFromPlan 一致）
    static func requestFromPlan(
        _ plan: MediaPlan, provider: ModuleProvider,
        title: String, start: Double,
        platformId: String = ""
    ) -> PlaybackRequest? {
        guard plan.lockedInfo == nil,
              plan.external == nil,
              plan.isPlayable else { return nil }
        let variants = plan.variants.filter(\.isPlayable).map { variant in
            PlaybackVariant(
                quality: variant.quality,
                url: URL(string: variant.url),
                // 同档备用线路随变体带走（双 CDN，与
                // 详情页 requestFromPlan 同口径）
                backupUrls: variant.backupUrls.compactMap {
                    URL(string: $0)
                },
                playlistText: variant.playlistText.isEmpty
                    ? nil : variant.playlistText,
                headers: variant.headers,
                lineName: variant.lineName,
                siteId: variant.siteId,
                decryptionKeyHex: variant.decryptionKeyHex
            )
        }
        return PlaybackRequest(
            url: URL(string: plan.url),
            backupUrls: plan.backupUrls.compactMap { URL(string: $0) },
            playlistText: plan.playlistText.isEmpty ? nil : plan.playlistText,
            headers: plan.headers,
            title: title,
            startPosition: start,
            variants: variants,
            quality: plan.quality,
            lineName: plan.lineName,
            siteId: plan.siteId,
            sourceId: provider.manifest.id,
            platformId: platformId,
            expectedDuration: Double(plan.durationMs) / 1000,
            decryptionKeyHex: plan.decryptionKeyHex,
            // 本工厂只供推荐流（详情页有自己的组装）：
            // 请求一律带馈流标记，缓冲定参按标记分流
            isFeedContext: true
        )
        // 403 主机避让在组装处先行：预解析缓存与
        // 门控预热拿到的就是备用主机请求，滑到时
        // 不再先撞一轮 403（引擎 load 另有兜底）
        .applyingHost403Preference(logContext: "推荐流预解析/起播")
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
                entry.platform = drama.platform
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
        session.onImmediateProgress = { session, position, duration in
            var entry = StationHistoryEntry()
            entry.dramaId = drama.id
            entry.source = drama.source.isEmpty
                ? provider.manifest.id : drama.source
            entry.sourceId = drama.sourceId
            entry.platform = drama.platform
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
            Task { @MainActor in
                guard settings.recordHistory else { return }
                historyStore.record(entry, immediate: true)
            }
        }
        // 切集回滚（181 合并核验）：取址失败恢
        // 复原 index/canNext/canPrevious——馈流
        // 自动连播/历史对齐不经播放页快照，旧版
        // 失败后会话停在没播成的集，进度/选集/
        // 连播全串集（播放页另有快照回滚，同值
        // 重复回滚无害）
        let switchTo: (PlaybackSession, Int) async
            -> PlaybackRequest? = { session, target in
            guard chapters.indices.contains(target)
            else { return nil }
            let oldIndex = session.index
            let oldCanNext = session.canNext
            let oldCanPrevious = session.canPrevious
            session.index = target
            session.canPrevious = target > 0
            session.canNext = target < chapters.count - 1
            // 预解析命中（修复轮 25）：切集跳过取址
            if let cached = session.cachedEpisode(target) {
                return cached
            }
            let request = await resolveRequest(
                provider: provider, drama: drama,
                chapters: chapters, index: target,
                startPosition: 0, session: session)
            if request == nil {
                session.index = oldIndex
                session.canNext = oldCanNext
                session.canPrevious = oldCanPrevious
            }
            return request
        }
        session.onNext = { session in
            await switchTo(session, session.index + 1)
        }
        session.onPrevious = { session in
            await switchTo(session, session.index - 1)
        }
        session.onSelectEpisode = { session, index in
            await switchTo(session, index)
        }
        session.onRefresh = { session in
            // 恢复重取址消费失败反馈（build252）
            await resolveRequest(
                provider: provider, drama: drama, chapters: chapters,
                index: session.index, startPosition: 0, session: session,
                feedback: session.consumeRecoveryFeedback()
            )
        }
        // 相邻集预解析（修复轮 25）：只取址存缓存，
        // 不推进 index；失败静默（切集时会正常再取）
        session.onPrefetchEpisode = provider.manifest.noPrefetch ? nil : { session, index in
            guard chapters.indices.contains(index),
                  session.cachedEpisode(index) == nil else { return }
            let savedError = session.lastError
            let savedLocked = session.lastLockedEpisode
            if let request = await resolveRequest(
                provider: provider, drama: drama, chapters: chapters,
                index: index, startPosition: 0, session: session
            ) {
                session.episodeCache[index] = (request, Date())
            } else {
                // 预解析失败不污染当前集提示（181）
                session.lastError = savedError
                session.lastLockedEpisode = savedLocked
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

    /// 内嵌当前集可用判定（抖音 1.0.8）：条目带
    /// chapter 内嵌梯子，且与续播目标一致才直用——
    /// 无历史播内嵌集；有历史只在历史集号正是内
    /// 嵌集且没看完时直用（带进度），其余情况内
    /// 嵌集不是要播的那集，老实走 detail 定集
    static func usablePreviewChapter(
        item: DramaItem, entry: StationHistoryEntry?
    ) -> ChapterItem? {
        guard let chapter = item.previewChapter else { return nil }
        // 梯子新鲜门：fetchedAt 超 60 分钟签名地址
        // 大概率过期，不直用（模块侧同口径）；无时
        // 间戳的内嵌集照常试，失败回落详情
        let fetchedAt = JSON.dictInt64(chapter.raw["fetchedAt"])
        if fetchedAt > 0,
           Date().timeIntervalSince1970 * 1000
               - Double(fetchedAt) > 3_600_000 {
            return nil
        }
        guard let entry else { return chapter }
        guard !entry.finished,
              HistoryResume.episodeNumber(
                fromLabel: chapter.episodeLabel)
                == entry.episodeNumber
        else { return nil }
        return chapter
    }

    /// 内嵌集的集下标（0 基）：集号解析不出按第 1 集
    static func previewIndex(_ chapter: ChapterItem) -> Int {
        max(0, (HistoryResume.episodeNumber(
            fromLabel: chapter.episodeLabel) ?? 1) - 1)
    }

    /// 内嵌梯子直取址：不拉 detail，chapter 原样
    /// 回传模块 resolveMedia（模块认 chapter.video
    /// 内嵌梯子零请求出计划）；index/total 按真实
    /// 集号/总集数给，不冒充单集剧
    static func resolvePreviewRequest(
        provider: ModuleProvider, item: DramaItem,
        chapter: ChapterItem, entry: StationHistoryEntry?,
        session: PlaybackSession
    ) async -> PlaybackRequest? {
        let index = previewIndex(chapter)
        let start = (entry != nil && entry?.finished == false)
            ? (entry?.position ?? 0) : 0
        do {
            let plan = try await provider.resolveMedia(
                drama: item, chapter: chapter, index: index,
                total: max(item.totalEpisodes, index + 1)
            )
            guard let request = requestFromPlan(
                plan, provider: provider,
                title: "\(item.title) · \(chapter.episodeLabel)",
                start: start, platformId: item.platform
            ) else {
                session.lastError = "模块没有返回可播放地址"
                return nil
            }
            return request
        } catch {
            session.lastError = error.localizedDescription
            session.lastLockedEpisode = error.lockedEpisodeInfo
            return nil
        }
    }

    /// 取址（与详情页 resolveRequest 一致）：失败把
    /// 原始错误写进 session.lastError 并返回 nil
    static func resolveRequest(
        provider: ModuleProvider, drama: DramaItem,
        chapters: [ChapterItem], index: Int,
        startPosition: Double, session: PlaybackSession,
        feedback: (forceRefresh: Bool,
                   failedSiteId: String,
                   failedLineName: String)? = nil
    ) async -> PlaybackRequest? {
        guard chapters.indices.contains(index) else { return nil }
        do {
            let plan = try await provider.resolveMedia(
                drama: drama,
                chapter: chapters[index],
                index: index,
                total: chapters.count,
                forceRefresh: feedback?.forceRefresh
                    ?? false,
                failedSiteId: feedback?.failedSiteId
                    ?? "",
                failedLineName: feedback?.failedLineName
                    ?? ""
            )
            guard let request = requestFromPlan(
                plan,
                provider: provider,
                title: "\(drama.title) · \(chapters[index].episodeLabel)",
                start: startPosition,
                platformId: drama.platform
            ) else {
                session.lastError = "模块没有返回可播放地址"
                return nil
            }
            return request
        } catch {
            session.lastError = error.localizedDescription
            session.lastLockedEpisode = error.lockedEpisodeInfo
            return nil
        }
    }
}

/// 推荐流的详情缓存：按剧 id 缓存 detail 结果（合并
/// 后的剧目 + 集数列表）。当前条激活时取详情定续播
/// 集，下一条只预取详情进这里、不解析媒体（修复轮
/// 17 规格）；失败不缓存，下次再试
///
/// 隔离口径（2.2.19，启动闪退根因）：本类必须是
/// @MainActor——旧版是普通类，detail() 等 async
/// 方法无隔离：@MainActor 调用方 await 它时方法体
/// 跳到全局并发池执行，同一时刻多条 detail/prefetch
/// 任务（首条激活 + 影子预热 +1/+2 + 地址预解析）
/// 在不同池线程上无锁读写 storage/inFlight，与主
/// 线程 take()/peek() 的同步读交错，字典在 rehash
/// 中途被读到损坏表项即 EXC_BAD_ACCESS（崩溃日志
/// LvguoNative-2026-12-07-112708.ips，启动后 0.34
/// 秒，主线程）。@MainActor 后全部访问串行在主线
/// 程，竞态按构造消除；await 模块调用时挂起不占
/// 主线程，不卡 UI
@MainActor
final class FeedDetailCache {
    private var storage: [String: (drama: DramaItem, chapters: [ChapterItem])] = [:]
    /// 在途合并（2.2.15，A2）：同一 id 的并发 detail
    /// 请求只发一次模块调用、共享结果——旧版无此合
    /// 并，父级预取、影子预热、正式激活三路会在
    /// storage 仍空时各发一次 detail，挤占模块运行
    /// 时池（同模块上限 4 实例、每实例串行）互相拖
    /// 慢。与 FeedResolveCache.awaitInFlight 同口径
    private var inFlight:
        [String: Task<(drama: DramaItem, chapters: [ChapterItem])?, Never>] = [:]

    func detail(
        for item: DramaItem, provider: ModuleProvider
    ) async -> (drama: DramaItem, chapters: [ChapterItem])? {
        if let cached = storage[item.id] { return cached }
        if let task = inFlight[item.id] {
            return await task.value
        }
        let task = Task {
            () -> (drama: DramaItem, chapters: [ChapterItem])? in
            // 先让出一拍：保证 inFlight 登记先于任务体
            // 推进（与 FeedResolveCache.prefetch 同口径）
            await Task.yield()
            do {
                let result = try await provider.detail(
                    sourceId: item.sourceId
                )
                let value = (
                    drama: StationPlaybackFactory.mergedDrama(
                        detail: result.drama, fallback: item
                    ),
                    chapters: result.chapters
                )
                // 上限收口：池子越扩越大、滑过的详情全
                // 留内存（每条一份选集数组）；超 80 条
                // 随机淘汰一条旧的，滑回时重新拉即可
                if storage.count >= 80, storage[item.id] == nil,
                   let evict = storage.keys.first {
                    storage[evict] = nil
                }
                storage[item.id] = value
                return value
            } catch {
                return nil
            }
        }
        inFlight[item.id] = task
        let value = await task.value
        inFlight[item.id] = nil
        return value
    }

    /// 预取下一条详情（不解析媒体）。条目带内嵌
    /// 梯子时不预取详情（抖音 1.0.8：首播直用内
    /// 嵌集，逐条补 detail 正是要省掉的那一跳；
    /// 详情只在激活后后台升级会话时拉当前一条）
    func prefetch(_ item: DramaItem, provider: ModuleProvider) {
        guard item.previewChapter == nil else { return }
        guard storage[item.id] == nil, inFlight[item.id] == nil
        else { return }
        Task { _ = await detail(for: item, provider: provider) }
    }
}

// MARK: - 推荐流已看记录（修复轮 23）

/// 推荐流已看记录：条目成为当前条即记一笔、落盘
/// 保留最近 300 条。宿主不洗牌、不按已看重排（保
/// 源的官方顺序，抖音 1.0.15）；已看记录只在用户
/// 下拉刷新时作 seen 交源去重换批
enum FeedSeenStore {
    private static let cap = 300
    private static var cachedIDs: [String]?
    /// 待落盘任务（合并写）：markSeen 在每次滑条时
    /// 调用，旧版当场同步写 JSON（含 .bak 拷贝）到
    /// 磁盘，正卡在滑动动画的主线程上；现只更新内存
    /// 缓存、2 秒无新标记才后台落盘一遍，连滑只写
    /// 最后一次。进程被杀最多丢最近 2 秒的已看标记，
    /// 只影响冷启动排序先后，可接受
    private static var pendingWrite: Task<Void, Never>?

    private static var fileURL: URL {
        AppData.directory.appendingPathComponent("feed-seen.json")
    }


    /// 清缓存全清（181 合并核验）：内存+待落盘
    /// 任务+文件（含 .bak）一起清，防清完后台
    /// drain 又写回来
    static func clear() {
        cachedIDs = []
        pendingWrite?.cancel()
        pendingWrite = nil
        AppData.deleteJSON(fileURL)
    }

    /// 已看 id 按最近优先（刷新 seen 组装用：封顶
    /// 截断时先保最近看过的）
    static func orderedIDs() -> [String] {
        Array(loadIDs().reversed())
    }

    static func markSeen(_ id: String) {
        var ids = loadIDs()
        if ids.last == id { return }
        ids.removeAll { $0 == id }
        ids.append(id)
        if ids.count > cap {
            ids.removeFirst(ids.count - cap)
        }
        cachedIDs = ids
        pendingWrite?.cancel()
        let snapshot = ids
        let url = fileURL
        pendingWrite = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            AppData.writeJSON(["ids": snapshot], to: url)
        }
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
///
/// 隔离口径（2.2.19，启动闪退根因）：与
/// FeedDetailCache 同理，必须是 @MainActor——旧版
/// 普通类的 async 方法（awaitInFlight、resolve）
/// 在全局并发池执行，读 inFlight 时与主线程的
/// prefetch 任务体写 storage/inFlight 交错，无锁
/// 读写同一张 Swift 字典即可能读到损坏表项而崩
/// （崩溃日志 LvguoNative-2026-12-07-112708.ips，
/// 启动后 0.34 秒，主线程）。@MainActor 后全部
/// 访问串行在主线程，竞态按构造消除
@MainActor
final class FeedResolveCache {
    private struct Entry {
        var request: PlaybackRequest
        var index: Int
        var createdAt: Date
        var warmFullRequested: Bool = false
    }

    private var storage: [String: Entry] = [:]
    private var inFlight: [String: Task<PlaybackRequest?, Never>] = [:]
    /// 在途预解析的整集预下资格：+2 先以 warmFull=false
    /// 预解析、滑一格变 +1 后升级为 true，落地时按升级后
    /// 的资格预下（旧版命中在途直接返回，资格永远丢）
    private var inFlightWarmFull: [String: Bool] = [:]

    /// 冷启动首帧闸（首条无感播放）：首条撤盖前预
    /// 解析只缓存地址、不发门控探针与整集预下——
    /// 两者都和首条起播抢带宽/连接。撤盖后由父级
    /// releaseDeferredWarm 一次性放行积压的预热
    var deferWarmUntilFirstFrame = true
    private var pendingWarm: [(request: PlaybackRequest, warmFull: Bool)] = []
    /// 错峰放行任务句柄：切源时取消，旧源积压的探
    /// 针/整集预下不许在新源首条起播期继续发
    private var deferredWarmTask: Task<Void, Never>?

    /// 首帧撤盖后放行积压预热（门控探针 + 整集预
    /// 下），之后新预解析照常即时预热
    func releaseDeferredWarm() {
        guard deferWarmUntilFirstFrame else { return }
        deferWarmUntilFirstFrame = false
        let pending = pendingWarm
        pendingWarm = []
        // 错峰放行（81 回归）：积压探针+整集预下同秒
        // 全发会和用户下滑换集抢带宽/CPU，逐条间隔
        // 0.5 秒发，整集预下另有单并发队列兜底
        deferredWarmTask?.cancel()
        deferredWarmTask = Task { @MainActor in
            for entry in pending {
                if Task.isCancelled { break }
                PlaybackEngine.warmVariantGate(for: entry.request)
                if entry.warmFull {
                    LocalFileServer.shared.warmProxyFull(
                        for: entry.request
                    )
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        if !pending.isEmpty {
            DiaryStore.shared.add(
                "冷启动首帧闸放行：积压预热 \(pending.count) 条"
                    + "（门控探针 + 整集预下）"
            )
        }
    }

    /// 切源重置首帧闸：取消在途错峰放行、清空旧源
    /// 积压预热、重新关闸——旧源的探针/整集预下不
    /// 许带到新源首条起播期抢带宽
    func resetWarmGateForSourceChange() {
        deferredWarmTask?.cancel()
        deferredWarmTask = nil
        pendingWarm = []
        // 积压被清，整集预下资格标记一并复位，切回
        // 本源时 prefetch 能重新补发，不被标记吞掉
        for id in Array(storage.keys) {
            storage[id]?.warmFullRequested = false
        }
        deferWarmUntilFirstFrame = true
    }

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
        detailCache: FeedDetailCache, entry: StationHistoryEntry?,
        warmFull: Bool = true
    ) {
        let id = item.id
        // 已缓存：过期条目删掉重解析（旧版只看存在与否，
        // 过期后 prefetch 永远早退、影子每轮 cache miss）；
        // 新鲜条目若本次要求整集预下而上次没要求（+2 变
        // +1），补发预下升级资格，不重复取址
        if let existing = storage[id] {
            if Date().timeIntervalSince(existing.createdAt)
                >= Self.freshness {
                storage[id] = nil
            } else {
                if warmFull, !existing.warmFullRequested {
                    storage[id]?.warmFullRequested = true
                    if deferWarmUntilFirstFrame {
                        let key = existing.request.url?.absoluteString
                        if let i = pendingWarm.firstIndex(where: {
                            key != nil
                                && $0.request.url?.absoluteString == key
                        }) {
                            pendingWarm[i].warmFull = true
                        } else {
                            pendingWarm.append(
                                (request: existing.request,
                                 warmFull: true)
                            )
                        }
                    } else {
                        LocalFileServer.shared.warmProxyFull(
                            for: existing.request
                        )
                    }
                }
                return
            }
        }
        if inFlight[id] != nil {
            if warmFull { inFlightWarmFull[id] = true }
            return
        }
        guard prefetchAllowed(moduleId: provider.manifest.id)
        else { return }
        // 过期条目顺手清掉：旧版只进不出，滑过的预
        // 解析请求（含签名地址）无限堆积
        if storage.count > 40 {
            let now = Date()
            storage = storage.filter {
                now.timeIntervalSince($0.value.createdAt) < Self.freshness
            }
        }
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
            let effectiveWarmFull = warmFull
                || (self.inFlightWarmFull.removeValue(forKey: id)
                    ?? false)
            if let resolved {
                self.storage[id] = Entry(
                    request: resolved.request,
                    index: resolved.index,
                    createdAt: Date(),
                    warmFullRequested: effectiveWarmFull
                )
                DiaryStore.shared.add(
                    "推荐流预解析完成：《\(item.title)》"
                        + "第 \(resolved.index + 1) 集地址已缓存"
                )
                // 预热同口径（2.2.3 补线）：地址一到
                // 手就把门控探完、整条流预下到本地，
                // 滑到这条时全是热的；两个 API 都异
                // 步静默，失败不影响预解析结果。冷启
                // 动首帧闸未放行时只积压不发（首条自
                // 己的整集预下同样推迟——它和首条起
                // 播抢同一条链路），撤盖后统一放行
                if self.deferWarmUntilFirstFrame {
                    let key = resolved.request.url?.absoluteString
                    if let existing = self.pendingWarm.firstIndex(
                        where: {
                            key != nil
                                && $0.request.url?.absoluteString
                                    == key
                        }
                    ) {
                        // 同条先以 +2 身份积压、后变 +1：
                        // 整集预下资格升级不丢
                        if effectiveWarmFull {
                            self.pendingWarm[existing].warmFull = true
                        }
                    } else {
                        self.pendingWarm.append(
                            (request: resolved.request,
                             warmFull: effectiveWarmFull)
                        )
                    }
                } else {
                    PlaybackEngine.warmVariantGate(for: resolved.request)
                    // +2 只探门控不整集预下（首页播放
                    // 卡）：+1 影子预热+整集预下已两路
                    // 取流，+2 再整集下载第三路同抢当
                    // 前条带宽；滑到 +2 变 +1 时地址已
                    // 热、再预下不迟
                    if effectiveWarmFull {
                        LocalFileServer.shared.warmProxyFull(
                            for: resolved.request
                        )
                    }
                }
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

    /// 已缓存预解析地址（build263 切条取消旧整下
    /// 目标时算保留集：新 +1 的预下不误杀）
    func cachedRequestURL(forItemId id: String) -> String? {
        storage[id]?.request.url?.absoluteString
    }

    /// 整下被切条取消后复位资格标记（build263）：
    /// 不复位的话条目再变 +1 时 prefetch 见
    /// warmFullRequested 已真就不再补发整下
    func resetWarmFullFlags(keepingItemIds: Set<String>) {
        for id in Array(storage.keys)
        where !keepingItemIds.contains(id) {
            storage[id]?.warmFullRequested = false
        }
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
        // 内嵌梯子优先（抖音 1.0.8）：预解析直接
        // resolveMedia 内嵌集，不先拉 detail；失败
        // 再回落详情路径（梯子过期/锁集确认等）
        if let chapter = StationPlaybackFactory
            .usablePreviewChapter(item: item, entry: entry) {
            let scratch = PlaybackSession()
            if let request = await StationPlaybackFactory
                .resolvePreviewRequest(
                    provider: provider, item: item,
                    chapter: chapter, entry: entry,
                    session: scratch
                ) {
                return (
                    request,
                    StationPlaybackFactory.previewIndex(chapter)
                )
            }
        }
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
    /// 切条末帧交接（用户定：首页切视频不许黑屏/
    /// 封面）：滑走条把末帧存这里，新条首帧上屏前
    /// 盖这张图、首帧到即撤——画面连续不断。只在
    /// 新条自身首帧前短暂顶替（盖图等待有 4 秒兜
    /// 底撤除），不长期冻在旧条画面
    @Published var handoffImage: UIImage?
    var handoffSourceId = ""
    var handoffAt = Date.distantPast
    func storeHandoff(_ image: UIImage, sourceId: String) {
        handoffImage = image
        handoffSourceId = sourceId
        handoffAt = Date()
    }
    /// 可用的交接帧：不是本条自己的、且新鲜（15 秒内）
    func handoff(for itemId: String) -> UIImage? {
        guard let handoffImage, handoffSourceId != itemId,
              Date().timeIntervalSince(handoffAt) < 15
        else { return nil }
        return handoffImage
    }
    // 切条末帧交接现行口径（用户定不许黑屏/封面，
    // 见上方字段注释）：滑走条采末帧存入本闸门，
    // 新条在自身首帧上屏前盖上一条末帧、首帧到
    // （或盖图等待 4 秒兜底）即撤；无可用交接帧
    // 时才回落本条封面/渐变。播放页切集的末帧/
    // 影子机制在 PlaybackEngine 内部
    // （kernelPrepareShadow），与此无关
}

/// 一次激活尝试的结果（修复轮 23 自格子拆出，
/// 2.2.15 随 attemptActivation 迁入影子盒子后改
/// 文件级）：loaded 已装载 / deferred 代次过期或
/// 被挂起（不算失败）/ failed 详情或取址失败
private enum FeedActivationOutcome {
    case loaded
    case deferred
    case failed
}

/// 影子盒子的上下文（2.2.15，A1/A3）：盒子的方法
/// （组装会话、取址、预热、释放）要用的协作对象
/// 一次打包，由父级 StationFeedView 构建——父级与
/// 格子看到的是同一批实例（环境对象在 App 层注
/// 入、缓存与闸门都是父级的 @State/@StateObject）
struct FeedShadowContext {
    let provider: ModuleProvider
    let detailCache: FeedDetailCache
    let resolveCache: FeedResolveCache
    let gate: FeedPlaybackGate
    let historyStore: HistoryStore
    let settings: SettingsStore
}

/// 影子盒子（2.2.15，A1 治本）：一条条目的引擎与
/// 全部播放/影子状态从 FeedCellView 迁到这里，按
/// 条目 id 由父级的登记表持有。格子视图只是渲染
/// 与手势层——视图被 LazyVStack 回收/重建时盒子
/// 纹丝不动，影子不再被 onDisappear 连根拔掉；
/// 格子重现时按 id 收养回同一个盒子（引擎、已开
/// 流、冻结的首帧全在）。真正释放只经父级调度：
/// 被滑过且退出候选面、切源/换池、内存警告、打
/// 开失败（releaseShadow 既有口径）
final class FeedShadowBox: ObservableObject {
    let item: DramaItem
    let context: FeedShadowContext
    let engine = PlaybackEngine()

    /// 渲染层要读的状态（格子 body 订阅）
    @Published var drama: DramaItem
    @Published var chapters: [ChapterItem] = []
    @Published var session: PlaybackSession?
    @Published var started = false
    @Published var resolving = false
    @Published var failed = false
    /// 播完进播放界面令牌（build259 老板定）：当前
    /// 集播完/到片尾不连播下一集、不切下一个视频，
    /// 自增令牌通知格子自动打开播放界面续播
    @Published var endedOpenToken = 0
    /// 当前会话是内嵌集单集会话（抖音 1.0.8 首播
    /// 直用梯子）：详情后台到货后升级为完整选集
    /// 会话，升级只做一次
    var previewOnlySession = false

    /// 激活代次（修复轮 18 自格子迁入）：每次整段
    /// 激活自增，滑走也自增；在途的旧激活/预热在
    /// 每个 await 后核对代次，过期无声收手
    var activationGeneration = 0
    var activating = false

    /// 候选位（父级按 activeIndex 维护，A3）：成为
    /// +1/+2 时置位、落点成当前条或退出候选面时清
    /// 除；candidateOffset 记 1/2，供预热延迟分档
    var isCandidate = false
    var isActiveItem = false
    var candidateOffset = 1

    /// 预热/影子机器（修复轮 25 / 2.2.6 线 1、线 4
    /// 自格子迁入，语义不变）：preheating/preheatTask
    /// 是预热在途标记与句柄（接管时先等它落地）；
    /// shadowEngaged = 影子身份成立、shadowReady =
    /// 首帧已到并冻结、shadowGeneration 作废旧轮询；
    /// shadowRetryTask/shadowRetryUsedForID 是打开失
    /// 败后的一次退避重预开记账
    var preheating = false
    var preheatTask: Task<Void, Never>?
    var shadowEngaged = false
    var shadowReady = false
    var shadowGeneration = 0
    var shadowWaitTask: Task<Void, Never>?
    var shadowRetryTask: Task<Void, Never>?
    var shadowRetryUsedForID: String?

    init(item: DramaItem, context: FeedShadowContext) {
        self.item = item
        self.context = context
        self.drama = item
    }

    // MARK: 候选位变迁（父级调度调用）

    /// 成为/保持候选位（A3）：新候选期清零影子重试
    /// 计数（2.2.6 线 4 旧口径在格子 onAppear/
    /// onChange 里做，现随候选权迁到父级）
    func noteBecameCandidate(offset: Int) {
        if !isCandidate { shadowRetryUsedForID = nil }
        isCandidate = true
        isActiveItem = false
        candidateOffset = offset
    }

    /// 成为当前条：候选标记清除，影子身份不动——
    /// 接管由格子的 activateIfNeeded 消费
    func noteBecameActive() {
        isActiveItem = true
        isCandidate = false
    }

    /// 退到上一条位置（被滑过后留在保留窗内）：候
    /// 选期结束——在途预热取消、已成影子按「已被
    /// 滑过」释放（修复轮 37 + 2.2.6 线 1 旧口径，
    /// 原在格子 onChange(of: isUpcoming) 落空分支）
    func noteBecameNeighbor() {
        if isCandidate {
            cancelPreheatForSkip()
            if shadowEngaged {
                releaseShadow(reason: "已被滑过")
            }
        }
        isCandidate = false
        isActiveItem = false
        cancelShadowRetry()
        shadowRetryUsedForID = nil
    }

    /// 在途预热取消（修复轮 37）：还没轮到就已被
    /// 滑过——继续装载只会和落点条抢带宽与 CPU，
    /// 当场取消；代次自增让已在 await 中的预热在
    /// 下一个守门处收手
    func cancelPreheatForSkip() {
        guard preheating else { return }
        preheatTask?.cancel()
        preheatTask = nil
        preheating = false
        activationGeneration += 1
        DiaryStore.shared.add(
            "推荐流预热取消：《\(item.title)》已被滑过，"
                + "停预热省资源"
        )
    }

    // MARK: 内嵌梯子首播（抖音 1.0.8）

    /// 推荐流激活出声准备（build263 没声音修复）：
    /// 退小窗 + 出声仲裁 + 无条件解静音 + 补激活
    /// 音频会话 + 声音状态日记。旧版解静音被
    /// shadowEngaged/takingOverShadow 守门，影子
    /// 身份先被摘掉时整段静音；推荐流规格恒有声，
    /// 不套播放页 startMuted
    private func prepareAudibleActivation() {
        PlaybackKeepAlive.shared
            .retireAdoptedPiPForHomePlayback(excluding: engine)
        engine.claimAudibleFocus()
        engine.setMuted(false)
        PlaybackEngine.ensureAudioSessionActive(
            reason: "推荐流激活")
        DiaryStore.shared.add(
            "推荐流激活声音：《\(item.title)》"
                + engine.mutedStateDescription)
    }

    /// 内嵌集激活：预解析缓存优先，其次直取址；
    /// 返回 nil = 内嵌失败可回落详情路径，锁集直
    /// 接 .failed 不重复打详情。装载成功后后台拉
    /// 详情升级完整选集会话（不挡首帧）
    @MainActor
    fileprivate func attemptPreviewActivation(
        generation: Int, autoplay: Bool,
        chapter: ChapterItem, entry: StationHistoryEntry?
    ) async -> FeedActivationOutcome? {
        let provider = context.provider
        let index = StationPlaybackFactory.previewIndex(chapter)
        var request = context.resolveCache.take(
            item: item, index: index
        )
        if request == nil {
            await context.resolveCache.awaitInFlight(id: item.id)
            guard generation == activationGeneration
            else { return .deferred }
            request = context.resolveCache.take(
                item: item, index: index
            )
        }
        let newSession = StationPlaybackFactory.makeSession(
            provider: provider, drama: item, chapters: [chapter],
            startIndex: 0, historyStore: context.historyStore,
            settings: context.settings
        )
        if request == nil {
            request = await StationPlaybackFactory
                .resolvePreviewRequest(
                    provider: provider, item: item,
                    chapter: chapter, entry: entry,
                    session: newSession
                )
            guard generation == activationGeneration
            else { return .deferred }
            if request == nil {
                if newSession.lastLockedEpisode != nil {
                    session = newSession
                    previewOnlySession = true
                    DiaryStore.shared.add(
                        "推荐流激活失败：《\(item.title)》内嵌集锁集"
                    )
                    return .failed
                }
                DiaryStore.shared.add(
                    "推荐流内嵌梯子取址失败：《\(item.title)》，回落详情"
                )
                return nil
            }
        }
        guard let request else { return nil }
        guard !context.gate.suspended else { return .deferred }
        drama = item
        chapters = [chapter]
        session = newSession
        previewOnlySession = true
        wireEngine(session: newSession)
        DiaryStore.shared.add(
            "推荐流激活：《\(item.title)》内嵌梯子直播第 "
                + "\(chapter.episodeLabel) 集，跳过详情"
        )
        if autoplay { prepareAudibleActivation() }
        engine.load(effectiveRequest(request), autoplay: autoplay)
        upgradePreviewSessionInBackground(chapter: chapter)
        return .loaded
    }

    /// 播后后台拉详情升级会话：完整选集/上下集
    /// 能力补齐，引擎装载不动、播放不中断。用户
    /// 已滑走/会话已换则只进详情缓存不升级
    @MainActor
    func upgradePreviewSessionInBackground(
        chapter: ChapterItem
    ) {
        let provider = context.provider
        Task { @MainActor [weak self] in
            guard let self,
                  let detail = await self.context.detailCache
                    .detail(for: self.item, provider: provider),
                  !detail.chapters.isEmpty,
                  self.previewOnlySession, self.started
            else { return }
            let index = detail.chapters.firstIndex {
                $0.episodeLabel == chapter.episodeLabel
            } ?? StationPlaybackFactory.resumeIndex(
                chapters: detail.chapters,
                entry: self.context.historyStore
                    .bestProgressEntry(
                        dramaId: detail.drama.id,
                        title: detail.drama.title,
                        source: detail.drama.source.isEmpty
                            ? provider.manifest.id
                            : detail.drama.source)
            )
            self.drama = detail.drama
            self.chapters = detail.chapters
            let full = StationPlaybackFactory.makeSession(
                provider: provider, drama: detail.drama,
                chapters: detail.chapters, startIndex: index,
                historyStore: self.context.historyStore,
                settings: self.context.settings
            )
            self.session = full
            self.previewOnlySession = false
            self.wireEngine(session: full)
            DiaryStore.shared.add(
                "推荐流会话升级：《\(self.item.title)》详情到货"
                    + "（共 \(detail.chapters.count) 集）"
            )
        }
    }

    // MARK: 激活尝试（自格子迁入，语义逐项不变）

    /// 一次完整的激活尝试（修复轮 23 从
    /// activateIfNeeded 拆出，供自动重试循环复
    /// 用）：拉详情 → 组装会话 → 取址（预解析缓存
    /// 优先）→ 装载。deferred = 代次已过期或当前被
    /// 挂起，不算失败、不消耗重试。2.2.15 起本函数
    /// 只供正式激活；影子预热改走 loadShadowFrom
    /// Caches（只吃已落地缓存，见 A2）
    @MainActor
    fileprivate func attemptActivation(
        generation: Int, autoplay: Bool
    ) async -> FeedActivationOutcome {
        let provider = context.provider
        // 内嵌梯子首播（抖音 1.0.8）：条目带当前集
        // 梯子且与续播目标一致时，不拉 detail 直接
        // 取址装载；详情改播后后台拉、升级选集会话
        let previewEntry = context.historyStore
            .bestProgressEntry(
                dramaId: item.id, title: item.title,
                source: item.source.isEmpty
                    ? provider.manifest.id : item.source)
        if let chapter = StationPlaybackFactory
            .usablePreviewChapter(item: item, entry: previewEntry) {
            let outcome = await attemptPreviewActivation(
                generation: generation, autoplay: autoplay,
                chapter: chapter, entry: previewEntry
            )
            if let outcome { return outcome }
            // 内嵌取址失败（非锁集）：回落详情路径
        }
        DiaryStore.shared.add("推荐流激活开始：《\(item.title)》拉详情")
        guard let detail = await context.detailCache.detail(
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
        let entry = context.historyStore.bestProgressEntry(
            dramaId: drama.id, title: drama.title,
            source: drama.source.isEmpty
                ? provider.manifest.id : drama.source)
        let index = StationPlaybackFactory.resumeIndex(
            chapters: chapters, entry: entry
        )
        let start = StationPlaybackFactory.resumeStart(
            chapters: chapters, index: index, entry: entry
        )
        let newSession = StationPlaybackFactory.makeSession(
            provider: provider, drama: drama, chapters: chapters,
            startIndex: index, historyStore: context.historyStore,
            settings: context.settings
        )
        session = newSession
        previewOnlySession = false
        wireEngine(session: newSession)
        // 预解析复用（修复轮 23）：命中新鲜缓存（集号
        // 一致）直接装载，省掉整段取址等待；有在途预
        // 解析就等它落地（同一条任务，不重复取址）
        var request = context.resolveCache.take(item: item, index: index)
        if request == nil {
            await context.resolveCache.awaitInFlight(id: item.id)
            guard generation == activationGeneration
            else { return .deferred }
            request = context.resolveCache.take(item: item, index: index)
        }
        if let request {
            DiaryStore.shared.add(
                "推荐流激活：《\(drama.title)》命中预解析缓存，跳过取址"
            )
            // 取址期间被挂起（切标签/进后台）：不装载，
            // 留 started + idle，闸门恢复时重入会整段重来
            guard !context.gate.suspended else {
                DiaryStore.shared.add(
                    "推荐流激活：《\(drama.title)》已取址但当前被挂起，暂不装载"
                )
                return .deferred
            }
            // 出声仲裁（2.2.16 补，格子侧）：正式激活
            // 装载出声前先 claim——小窗（KeepAlive 托
            // 管的播放页引擎）还在出声时，本条装载完
            // 成出声即双声道；先把对方暂停，本条再装
            // 载。预热不走本函数（走 loadShadowFrom
            // Caches、autoplay 恒假），autoplay 为假
            // 时同样不调，不误伤影子
            if autoplay { prepareAudibleActivation() }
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
                    + (newSession.lastLockedEpisode.map {
                        "（锁集：第 \($0.episode)/\($0.total) 集 · 解锁 \($0.unlockType)/\($0.unlockBtnText)）"
                    } ?? "")
            )
            return .failed
        }
        guard generation == activationGeneration else { return .deferred }
        guard !context.gate.suspended else {
            DiaryStore.shared.add(
                "推荐流激活：《\(drama.title)》已取址但当前被挂起，暂不装载"
            )
            return .deferred
        }
        DiaryStore.shared.add(
            "推荐流激活：《\(drama.title)》已取址，"
                + (autoplay ? "装载引擎开始播放" : "装载引擎预热待命")
        )
        // 出声仲裁（2.2.16 补，格子侧）：与缓存命中
        // 支同口径，装载出声前先 claim（见上）
        if autoplay { prepareAudibleActivation() }
        engine.load(effectiveRequest(resolved), autoplay: autoplay)
        return .loaded
    }

    // MARK: 影子预热（2.2.15，A2/A3：父级调度、只吃缓存）

    /// 影子候选位引擎预热（修复轮 25 的预热 + 2.2.6
    /// 线 1 的影子身份，2.2.15 改由父级按
    /// activeIndex 调度、不依赖格子视图是否实例
    /// 化）：开流前先静音，装载走 autoplay: false，
    /// 首帧一到即冻结待命；用户滑到时接管直接
    /// play()，省掉取址+开流+等首帧的整段串行等
    /// 待。延迟分档（A2(c)）：+1 位去掉旧版 0.35 秒
    /// 固定延迟——当前条的起播窗口已由数据预取承
    /// 担，+1 每晚 0.35 秒都在和用户的滑动赛跑；
    /// +2 位保留 0.35 秒错峰，不与 +1 同时抢模块池
    /// 与带宽（在途合并已消掉重复请求，这里只是错
    /// 开装载时刻，不是节流）
    func startPreheat() {
        guard isCandidate, candidateOffset == 1,
              !isActiveItem, !started, !preheating,
              !context.gate.suspended else { return }
        preheating = true
        // 影子身份（2.2.6 线 1）：开流前先把声音掐掉
        //（系统内核直接静音它自己的 AVPlayer；软件
        // 内核表面 attach 时读的正是这个值，与播放
        // 页 startMuted 同口径），保证影子从第一帧
        // 起就静音
        shadowEngaged = true
        shadowReady = false
        shadowGeneration += 1
        let generation = shadowGeneration
        // build263：影子临时静音只动 effective，
        // desiredMuted 保留供摘身份/释放恢复
        engine.applyTemporaryMuted(true)
        let delay: UInt64 = candidateOffset >= 2 ? 350_000_000 : 0
        preheatTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.preheating = false
                self.preheatTask = nil
            }
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled,
                  self.isCandidate, !self.isActiveItem,
                  !self.started, !self.context.gate.suspended
            else { return }
            await self.loadShadowFromCaches(generation: generation)
        }
    }

    /// 预热装载（2.2.15，A2(b) 砍链）：只吃已落地
    /// 的详情/地址缓存——先确保父级预取在跑（详情
    /// + 地址，重复发起被缓存的在途合并挡下），再
    /// 等它们落地（只等在途、绝不自己现拉详情/现
    /// 解析）；落地后关键路径只剩组装会话 + 装载 +
    /// 等首帧。缓存最终没落地（预取失败/集号不
    /// 合）就本轮不装载：记一行缓存未落地、不走
    /// 「打开失败」释放口径（什么都没装载过），等
    /// 下一轮父级调度（滑到下一条/闸门恢复）再试
    @MainActor
    private func loadShadowFromCaches(generation: Int) async {
        let provider = context.provider
        let entry = context.historyStore.bestProgressEntry(
            dramaId: item.id, title: item.title,
            source: item.source.isEmpty
                ? provider.manifest.id : item.source)
        // 内嵌梯子（抖音 1.0.8）：影子预开也不等
        // 详情，预解析走内嵌集、会话先单集，激活
        // 后后台升级完整选集（同正式激活口径）
        let preview = StationPlaybackFactory
            .usablePreviewChapter(item: item, entry: entry)
        context.detailCache.prefetch(item, provider: provider)
        context.resolveCache.prefetch(
            item: item, provider: provider,
            detailCache: context.detailCache,
            entry: entry
        )
        let detail: (drama: DramaItem, chapters: [ChapterItem])
        if let preview {
            detail = (drama: item, chapters: [preview])
        } else if let fetched = await context.detailCache.detail(
            for: item, provider: provider
        ), !fetched.chapters.isEmpty {
            detail = fetched
        } else {
            noteShadowCacheMiss()
            return
        }
        await context.resolveCache.awaitInFlight(id: item.id)
        // 等待期间的变迁守门：被滑过（任务已取消/
        // 影子代次已变）或闸门挂起——装载根本没发
        // 出，按 releaseShadow 同口径清干净（与
        // 2.2.14 .deferred 复位同理），闸门恢复/下
        // 轮调度时 startPreheat 才能真正重跑
        guard !Task.isCancelled,
              shadowEngaged, generation == shadowGeneration,
              isCandidate, !isActiveItem, !started else {
            if shadowEngaged {
                releaseShadow(
                    reason: context.gate.suspended ? "挂起暂缓" : "代次过期"
                )
            }
            return
        }
        guard !context.gate.suspended else {
            releaseShadow(reason: "挂起暂缓")
            return
        }
        drama = detail.drama
        chapters = detail.chapters
        let index = preview != nil ? 0
            : StationPlaybackFactory.resumeIndex(
                chapters: chapters, entry: entry
            )
        let newSession = StationPlaybackFactory.makeSession(
            provider: provider, drama: drama, chapters: chapters,
            startIndex: index, historyStore: context.historyStore,
            settings: context.settings
        )
        session = newSession
        previewOnlySession = preview != nil
        wireEngine(session: newSession)
        // 预解析缓存按真实集下标存（内嵌集 ep-1），
        // 单集会话下标恒 0，两处口径在此对齐
        let cacheIndex = preview.map {
            StationPlaybackFactory.previewIndex($0)
        } ?? index
        guard let request = context.resolveCache.take(
            item: item, index: cacheIndex
        ) else {
            noteShadowCacheMiss()
            return
        }
        DiaryStore.shared.add(
            "推荐流预热：《\(item.title)》提前装载待命"
        )
        started = true
        engine.feedShadowPreheatNeedsFrame = true
        engine.load(effectiveRequest(request), autoplay: false)
        if shadowEngaged {
            watchShadowFirstFrame(generation: generation)
        }
    }

    /// 预热缓存未落地收手（2.2.15，A2）：详情/地址
    /// 预取没成功时影子本轮不起——摘影子身份但不
    /// 作废装载（从未装载）、不消耗打开失败的退避
    /// 重试额度，与「打开失败」严格区分
    private func noteShadowCacheMiss() {
        guard shadowEngaged else { return }
        engine.feedShadowPreheatNeedsFrame = false
        shadowEngaged = false
        shadowReady = false
        // build263：摘影子身份必须恢复 desiredMuted，
        // 旧版漏解静音、激活守门又跳过，整段无声
        engine.restoreDesiredMuted()
        DiaryStore.shared.add(
            "推荐流预热：《\(item.title)》详情/地址缓存未落地，"
                + "本轮不装载（等下轮调度）"
        )
    }

    /// 影子首帧证据（2.2.6 线 1）：软件内核查渲染视
    /// 图真拿到过解码帧；系统内核在影子态恒为暂停、
    /// 改取引擎自己的就绪口径（installItem 以
    /// readyToPlay 为系统内核的首帧/上屏证据）
    private func shadowFirstFrameEvidence() -> Bool {
        if engine.activeKernel == .software {
            return engine.softwareControl?
                .kernelHasRenderedFrame() ?? false
        }
        return engine.phase == .ready
    }

    /// 等影子首帧（2.2.6 线 1）：150 毫秒一拍轮询，
    /// 证据到手即冻结；打开失败（phase 落 .failed）
    /// 当场释放；30 秒封顶——等不到就保持「影子未
    /// 就绪」，滑到时由 activateIfNeeded 走既有路径
    private func watchShadowFirstFrame(generation: Int) {
        shadowWaitTask?.cancel()
        shadowWaitTask = Task { [weak self] in
            // 无表面轮询不计上限（2.3.3，问题 1）：软件
            // 内核离屏时表面不存在，首帧证据恒假；按
            // 拍数封顶会让表面晚出现时轮询已耗尽、影
            // 子开播后无人冻结。系统内核证据只看
            // phase，不涉表面，照常计数。轮询随影子
            // 释放终止（shadowEngaged/代次守门），不
            // 会无限空转
            var polls = 0
            while polls < 200 {
                guard let self, self.shadowEngaged,
                      generation == self.shadowGeneration,
                      !Task.isCancelled else { return }
                if self.engine.phase == .failed {
                    self.releaseShadow(reason: "打开失败")
                    return
                }
                if self.shadowFirstFrameEvidence() {
                    self.freezeShadow()
                    return
                }
                if self.engine.activeKernel != .software
                    || self.engine.softwareControl != nil {
                    polls += 1
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            // 超时出口（拍数耗尽仍无首帧证据）：清待首
            // 帧标记——不清的话标记常驻，之后正式条闸
            // 门暂停时表面重建仍按影子口径自起播，离窗
            // 复活。代次已变/已释放时标记归新一轮管，
            // 不许旧轮询顺手清掉
            guard let self, self.shadowEngaged,
                  generation == self.shadowGeneration,
                  !Task.isCancelled else { return }
            self.engine.feedShadowPreheatNeedsFrame = false
        }
    }

    /// 影子冻结（2.2.6 线 1）：首帧已在表面上，把播
    /// 放停在这一帧冻住——系统内核本就因 intentToPlay
    /// 为假停着，pause 只是对齐；软件内核 attach 时
    /// 是自动播放的，这一 pause 是它真停下来的唯一
    /// 一下，此后不再持续解码
    private func freezeShadow() {
        engine.feedShadowPreheatNeedsFrame = false
        engine.pause()
        engine.applyTemporaryMuted(true)
        shadowReady = true
        DiaryStore.shared.add(
            "推荐流影子预开：首帧就绪（《\(item.title)》）"
        )
    }

    /// 影子释放（2.2.6 线 1）：摘身份、停轮询、引擎
    /// 暂停后保留（shutdown 是一次性终局关停，待命
    /// 条目之后还要被激活/再预开，不能用）；装载状
    /// 态复位，下次激活整段重来。全部释放路径（滑
    /// 过 / 离场 / 打开失败 / 内存警告）都经此一处
    /// 落日记，不重复记账（身份已摘时直接返回）
    func releaseShadow(reason: String) {
        guard shadowEngaged else { return }
        shadowEngaged = false
        shadowReady = false
        shadowGeneration += 1
        shadowWaitTask?.cancel()
        shadowWaitTask = nil
        engine.feedShadowPreheatNeedsFrame = false
        engine.pause()
        // build263：释放摘身份恢复 desiredMuted
        engine.restoreDesiredMuted()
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
        // 下一条时安排一次退避重预开；其余释放原因
        // 一律作废待重试（与 scheduleShadowRetry 内
        // 的到点守门互为兜底）
        if reason == "打开失败" {
            scheduleShadowRetry()
        } else {
            cancelShadowRetry()
        }
    }

    /// 影子待重试作废（2.2.6 线 4）：接管 / 离场 /
    /// 被滑过 / 内存警告共用——任务取消后其代次守
    /// 门也随之失效，不会再碰任何状态
    func cancelShadowRetry() {
        shadowRetryTask?.cancel()
        shadowRetryTask = nil
    }

    /// 影子重预开安排（2.2.6 线 4）：打开失败释放后
    /// 本条仍是影子候选位才有意义——退避 2 秒后复
    /// 用 startPreheat 的影子流程重走一遍。每条目
    /// 每轮候选期最多一次：shadowRetryUsedForID 在
    /// 安排时即占用；任务带影子代次守门，期间的接
    /// 管 / 再预开 / 释放都会让它过期收手
    private func scheduleShadowRetry() {
        guard isCandidate, !isActiveItem, !context.gate.suspended
        else { return }
        guard shadowRetryUsedForID != item.id else { return }
        shadowRetryUsedForID = item.id
        shadowRetryTask?.cancel()
        let generation = shadowGeneration
        let title = item.title
        shadowRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.shadowRetryTask = nil
            guard generation == self.shadowGeneration,
                  self.isCandidate, !self.isActiveItem,
                  !self.started, !self.preheating,
                  !self.shadowEngaged,
                  !self.context.gate.suspended else { return }
            DiaryStore.shared.add(
                "推荐流影子重预开：打开失败后重试（《\(title)》）"
            )
            self.startPreheat()
        }
    }

    /// 影子接管量化（2.2.6 线 1）：从成为当前条的时
    /// 刻起、等首帧证据真到手才落行——量的就是用户
    /// 眼睛能看到的「滑过去多久画面动起来」。证据
    /// 2 秒内等不到就不落行（由首帧撤盖日记取证）。
    /// 成为当前条的时刻由格子传入（becameActiveAt
    /// 是格子的视图级记账，留在格子侧）
    func logShadowTakeover(since: Date) {
        let title = item.title
        Task { [weak self] in
            guard let self else { return }
            for _ in 0..<40 {
                if self.firstFrameEvidence() { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard self.firstFrameEvidence() else { return }
            let waited = Int(Date().timeIntervalSince(since) * 1000)
            DiaryStore.shared.add(
                "推荐流影子接管：切换即播（等待 \(waited) 毫秒）"
                    + "（《\(title)》）"
            )
        }
    }

    /// 首帧上屏证据（修复轮 37，自格子迁入供接管量
    /// 化用）：软件内核查渲染视图真拿到过解码帧；
    /// 系统内核取引擎「就绪 + 在播」组合
    private func firstFrameEvidence() -> Bool {
        if engine.activeKernel == .software {
            return engine.softwareControl?
                .kernelHasRenderedFrame() ?? false
        }
        return engine.phase == .ready && engine.isPlaying
    }

    /// 引擎接线（与全屏页同语义的最小集）：进度写
    /// 历史（经会话）、播完/片尾自动连播下一集、失
    /// 败恢复由引擎先切 backupUrls 备用线路（不同
    /// 主机优先、每条只试一次），切完才经 onRecover
    /// 重新取址。流内有声播放：不套全屏页
    /// 的「默认静音」设置（推荐流规格为有声）。
    /// 闭包一律 [weak self]：盒子持有引擎、引擎持
    /// 有回调，强引用成环会让销毁的盒子永不释放
    @MainActor
    private func wireEngine(session: PlaybackSession) {
        let settings = context.settings
        // 倍速记忆（改动15）：开则用上次在播放器里
        // 选的倍速，关则用默认倍速（与全屏页同口径）
        engine.playbackRate = Float(
            settings.speedMemoryEnabled
                && settings.rememberedSpeed > 0
                ? settings.rememberedSpeed : settings.speed
        )
        // build259：推荐流只播 1 集真播完才进播放
        // 界面，片尾阈值在流内关闭，不提前跳走
        engine.outroThreshold = 0
        // 闭包快照（2.2.16 编译修复）：onEnded/
        // onOutroReached 是非隔离闭包，不许在闭包内
        // 读 @MainActor 的 settings——接线时先把开关
        // 读成本地值（与 outroThreshold 同口径，接线
        // 时刻为准），闭包只捕获这个 Bool
        engine.onProgress = { [weak self] position, duration in
            // 影子隔离（2.2.6 线 1）：待命期间的进度回
            // 调不许落历史——接管后才算正式播放
            guard let self, !self.shadowEngaged else { return }
            session.onProgress?(session, position, duration)
        }
        // 暂停立即推（159，影子守卫同上）
        engine.onPaused = { [weak self] position, duration in
            guard let self, !self.shadowEngaged else { return }
            if let immediate = session.onImmediateProgress {
                immediate(session, position, duration)
            } else {
                session.onProgress?(session, position, duration)
            }
        }
        // build259 老板定：推荐流只播 1 集，播完/到
        // 片尾不连播下一集、不切下一个视频，自动进
        // 播放界面续播（格子监听 endedOpenToken 开
        // 全屏播放页，同会话同集同进度）。影子隔离
        // 不变：待命条目不许自己触发
        engine.onEnded = { [weak self] in
            guard let self, !self.shadowEngaged else { return }
            self.requestOpenPlayerAfterEnd(reason: "播完")
        }
        engine.onOutroReached = { [weak self] in
            guard let self, !self.shadowEngaged else { return }
            self.requestOpenPlayerAfterEnd(reason: "到片尾")
        }
        engine.onRecover = { [weak self] _, _ in
            // 播放反馈契约（build252）：推荐流恢复
            // 重取址同样记失败线路，取址闭包消费
            if let current = self?.engine.currentRequest {
                session.noteRecoveryFailure(current)
            }
            return await session.onRefresh?(session)
        }
    }

    /// 播完进播放界面（build259）：只对当前条生效，
    /// 闸门挂起（离开首页）不弹页；令牌自增由格子
    /// 打开全屏播放页续播
    private func requestOpenPlayerAfterEnd(reason: String) {
        guard isActiveItem, !context.gate.suspended else { return }
        DiaryStore.shared.add(
            "推荐流播完进播放界面：《\(item.title)》\(reason)，"
                + "不连播下一集，自动打开播放界面续播"
        )
        endedOpenToken += 1
    }

    /// 跳过片头（与全屏页 effectiveRequest 一致）
    @MainActor
    func effectiveRequest(_ base: PlaybackRequest) -> PlaybackRequest {
        var result = base
        let intro = Double(context.settings.skipIntroSeconds)
        if intro > 0, result.startPosition < intro {
            result.startPosition = intro
        }
        return result
    }

    /// 与历史对齐（全屏页播过之后）：集数变了走会
    /// 话选集重开，集数没变只 seek 到历史进度
    @MainActor
    func syncFromHistory() {
        guard let session,
              let entry = context.historyStore
                  .bestProgressEntry(
                      dramaId: drama.id, title: drama.title,
                      source: drama.source.isEmpty
                          ? context.provider.manifest.id
                          : drama.source)
        else { return }
        let historyIndex = StationPlaybackFactory.resumeIndex(
            chapters: chapters, entry: entry
        )
        if historyIndex != session.index {
            Task { [weak self] in
                guard let self else { return }
                if let request = await session.onSelectEpisode?(
                    session, historyIndex
                ), !self.context.gate.suspended {
                    // build263：历史对齐切集装载前无条件
                    // 解静音（推荐流恒有声）
                    self.engine.setMuted(false)
                    self.engine.load(
                        self.effectiveRequest(request),
                        autoplay: true, isSwitch: true
                    )
                }
            }
        } else if !entry.finished,
                  abs(entry.position - engine.currentTime) > 3 {
            engine.seek(to: entry.position)
        }
    }

    /// 盒子销毁（父级登记表调用）：在途预热/重试全
    /// 部取消，影子身份按传入原因释放（作废装载），
    /// 最后关停引擎——终局拆除只发生在这里（退出
    /// 保留窗 / 切源换池），视图消失永远走不到这一步
    func dispose(shadowReason: String) {
        isActiveItem = false
        activationGeneration += 1
        preheatTask?.cancel()
        preheatTask = nil
        preheating = false
        cancelShadowRetry()
        if shadowEngaged {
            releaseShadow(reason: shadowReason)
        }
        engine.shutdown()
    }
}

/// 影子登记表（2.2.15，A1/A3）：父级 StationFeedView
/// 按条目 id 持有全部影子盒子。取盒子是 get-or-create
/// （格子在 body 里按 id 取自己那只，盒子不存在才建）
/// ——纯类内字典操作、不碰 SwiftUI 状态，body 求值期
/// 调用也安全；盒子本身是 ObservableObject，格子经
/// @ObservedObject 订阅其渲染状态
final class FeedShadowRegistry {
    private var boxes: [String: FeedShadowBox] = [:]

    func box(
        for item: DramaItem, context: FeedShadowContext
    ) -> FeedShadowBox {
        if let existing = boxes[item.id] { return existing }
        let created = FeedShadowBox(item: item, context: context)
        boxes[item.id] = created
        return created
    }

    func existingBox(for id: String) -> FeedShadowBox? {
        boxes[id]
    }

    var allBoxes: [FeedShadowBox] { Array(boxes.values) }

    func dispose(_ box: FeedShadowBox, shadowReason: String) {
        boxes[box.item.id] = nil
        box.dispose(shadowReason: shadowReason)
    }

    func disposeAll(shadowReason: String) {
        let all = allBoxes
        boxes.removeAll()
        for box in all {
            box.dispose(shadowReason: shadowReason)
        }
    }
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
    /// 短视频模式（抖音 1.0.13 开关开）：条目叠右侧
    /// 栏/底部作者文案，动作走模块 accountEntry
    var shortVideoMode: Bool = false
    /// 首帧撤盖通知（冷启动首条无感播放）：本视图
    /// 首条（或滑到的当前条）首帧撤盖时回调一次，
    /// HomeView 据此放行分类/第一页并行刷新与全量
    /// 封面预取——撤盖前只保首条起播
    /// 手动刷新换批代次（抖音 1.0.15）：HomeView
    /// 下拉/重试刷新成功换批后自增，本视图据此整
    /// 池重置到新批（同分类新到货的并尾逻辑不换批）
    var refreshGeneration: Int = 0
    /// 下拉刷新回调：把当前已见 id（池内条目 +
    /// 已看记录）交给 HomeView 走 refresh+seen
    /// 换批；首开/扩池/续拉不经这里、不传 refresh
    var onPullRefresh: ([String]) async -> Void = { _ in }
    var onFirstFrameLifted: () -> Void = {}

    @EnvironmentObject private var tabSelection: TabSelectionStore
    @EnvironmentObject private var historyStore: HistoryStore
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var items: [DramaItem] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var loadingMore = false
    /// 冷启动扩池只做一次（修复轮 29）
    @State private var poolWidened = false
    /// 扩池/续拉共用的在途页码守门（同池代次内）：
    /// 两路同拉一页会重复打源、页码互相覆盖
    @State private var inFlightCatalogPage: Int?
    @State private var inFlightCatalogGeneration = -1
    /// 池子代次：切分类/切源换池时自增，在途扩池与
    /// 续拉回来先对代次——旧版无守门，旧池的扩池
    /// 任务会把旧分类条目拼进新池（串池）
    @State private var poolGeneration = 0
    /// 本实例绑定的分类（修复轮 29）：initialItems
    /// 变化时靠它区分「同分类新到货」与「切了分类」
    @State private var boundCategoryId = ""
    @State private var activeId: String?
    /// 冷启动首帧闸（首条无感播放）：撤盖前不扩池、
    /// 不预取 +1/+2 详情/地址、不影子预热、不整集
    /// 预下（resolveCache 侧积压），全部带宽与 JS
    /// 池只供首条详情+取址+起播；撤盖后一次性放行
    @State private var firstFrameLifted = false
    @State private var detailCache = FeedDetailCache()
    @State private var resolveCache = FeedResolveCache()
    @StateObject private var gate = FeedPlaybackGate()
    /// 影子登记表（2.2.15，A1/A3）：按条目 id 持有
    /// 全部影子盒子（引擎与播放/影子状态的真正所有
    /// 者）；候选调度（谁预热、谁释放）由本视图按
    /// activeIndex 统一发令，见 syncShadowBoxes。登
    /// 记表本身不发发布通知（盒子各自是
    /// ObservableObject），故用 @State 持引用即可
    @State private var shadowRegistry = FeedShadowRegistry()

    /// 影子盒子上下文（2.2.15）：父级与格子看到的是
    /// 同一批协作对象实例，打包一次供建盒子时注入
    private var shadowContext: FeedShadowContext {
        FeedShadowContext(
            provider: provider,
            detailCache: detailCache,
            resolveCache: resolveCache,
            gate: gate,
            historyStore: historyStore,
            settings: settings
        )
    }

    var body: some View {
        // 真全屏（修复轮 18）：流整体忽略安全区，条目
        // 高度用 GeometryReader 实测的整屏高（含安全
        // 区）逐条钉死——旧版靠 containerRelativeFrame
        // 取高，真机上塌陷成封面比例（一屏挤多条、
        // 分页与可见性判定全乱），是「不是全屏」与
        // 「不播放」的共同土壤
        // 当前下标只算一次：旧版每格 isNext/isNextNext
        // 各做一遍 firstIndex 全表扫描，body 重算即
        // O(n²)，池子扩到上百条时滑动跟手性直接受累
        let currentIndex = activeIndex
        // 下一条/下下条 id 只算一次：旧版每 body 全表
        // Array(enumerated()) 拷贝，引擎进度发布牵动
        // 重算时与滑动同帧分配整表数组
        let nextId = currentIndex.flatMap {
            items.indices.contains($0 + 1) ? items[$0 + 1].id : nil
        }
        let nextNextId = currentIndex.flatMap {
            items.indices.contains($0 + 2) ? items[$0 + 2].id : nil
        }
        return GeometryReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        FeedCellView(
                            item: item,
                            provider: provider,
                            isActive: item.id == activeId,
                            isNext: item.id == nextId,
                            isNextNext: item.id == nextNextId,
                            box: shadowRegistry.box(
                                for: item, context: shadowContext
                            ),
                            gate: gate,
                            cellSize: proxy.size,
                            shortVideoMode: shortVideoMode,
                            onCoverLifted: {
                                noteFirstFrameLifted()
                            }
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
            // build262 停稳导航栏出现
            .onScrollPhaseChange { _, phase in
                if phase == .idle {
                    tabSelection.setTabBarExpanded(true)
                }
            }
            // 下拉刷新换批（抖音 1.0.15）：第一条处
            // 下拉触发，seen=池内 id/sourceId 双写 +
            // 已看记录（最近优先），源绕缓存换一批
            // 并去重；新批到货经 refreshGeneration
            // 整池重置、回第一条、保官方顺序不洗牌
            .refreshable {
                await onPullRefresh(
                    items.flatMap { [$0.id, $0.sourceId] }
                        + FeedSeenStore.orderedIDs()
                )
            }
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
                // 官方顺序原样上池（宿主不洗牌）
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
                // 冷启动首帧闸：+1/+2 预取、影子预热、
                // 扩池全部推迟到首条撤盖后（见
                // noteFirstFrameLifted）——旧版首屏一出
                // 现就四路并发（扩池三页 + 两条预取 +
                // 双影子 + 整集预下），与首条详情/取
                // 址抢 JS 池和带宽，首帧被拖到 2 秒外
                syncShadowBoxes()
            }
            updateGate()
            // 首帧闸兜底：首条失败或 8 秒无首帧信号
            // 时也放行后台活（与盖图超时兜底同量级），
            // 不让扩池/预取永久积压
            if !firstFrameLifted {
                Task {
                    try? await Task.sleep(
                        nanoseconds: 8_000_000_000
                    )
                    noteFirstFrameLifted()
                }
            }
        }
        .onDisappear {
            gate.suspended = true
            pauseAllFeedEngines()
        }
        .onChange(of: activeId) { _, newId in
            tabSelection.setTabBarExpanded(true)
            if let newId { FeedSeenStore.markSeen(newId) }
            // build263 切条取消旧整集预下目标：只保留
            // 新 +1 的预下（当前条自己的整下与起播
            // 同抢带宽，一并取消）；被取消条目的整下
            // 资格标记复位，再变 +1 时能重新预下
            if let index = activeIndex {
                var keepIds = Set<String>()
                var keepURLs = Set<String>()
                if items.indices.contains(index + 1) {
                    let ahead = items[index + 1]
                    keepIds.insert(ahead.id)
                    if let url = resolveCache
                        .cachedRequestURL(forItemId: ahead.id) {
                        keepURLs.insert(url)
                    }
                }
                LocalFileServer.shared.cancelFullWarms(
                    keepingURLs: keepURLs, reason: "推荐流切条")
                resolveCache.resetWarmFullFlags(
                    keepingItemIds: keepIds)
            }
            // 首帧闸未放行时滑条也不启动预取/影子
            // （当前条自己起播优先，撤盖后统一补）
            if firstFrameLifted {
                prefetchNextAndMaybeLoadMore()
            }
            syncShadowBoxes()
        }
        .onChange(of: initialItems) { _, newItems in
            handleFreshInitialItems(newItems)
        }
        .onChange(of: refreshGeneration) { _, _ in
            // 手动刷新换批到货：整池重置到新批官方
            // 顺序并回第一条（与 initialItems 并尾
            // 的先后无关：并尾只补缺、重置以新批为准）
            guard !initialItems.isEmpty else { return }
            boundCategoryId = categoryId
            resetPool(with: initialItems)
            DiaryStore.shared.add(
                "推荐流下拉刷新换批：整池重置共 \(items.count) 条"
            )
        }
        .onChange(of: provider.manifest.id) { _, _ in
            // 切源重关首帧闸：本视图实例跨源存活，
            // 旧源已放行的闸不许带到新源首条；8 秒
            // 兜底与 onAppear 同口径重排
            firstFrameLifted = false
            resolveCache.resetWarmGateForSourceChange()
            Task {
                try? await Task.sleep(
                    nanoseconds: 8_000_000_000
                )
                noteFirstFrameLifted()
            }
        }
        .onChange(of: scenePhase) { _, _ in updateGate() }
        .onChange(of: tabSelection.selected) { _, _ in updateGate() }
        .onChange(of: navSuspended) { _, _ in updateGate() }
        .onChange(of: gate.suspended) { _, suspended in
            DiaryStore.shared.add(
                suspended ? "推荐流闸门挂起：离开推荐流，当前条暂停"
                    : "推荐流闸门恢复：回到推荐流，当前条续播"
            )
            // 闸门恢复补调度（2.2.15，A3）：挂起期被挡
            // 下或按「挂起暂缓」释放的影子，恢复时由
            // 父级统一重跑预热（取代旧版格子内的补预
            // 热钩子——影子已归父级持有，格子无此责）
            if suspended {
                pauseAllFeedEngines()
            } else { syncShadowBoxes() }
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: UIApplication.didReceiveMemoryWarningNotification
            )
        ) { _ in
            // 内存警告让位（2.2.6 线 1，自格子迁到父
            // 级）：候选影子是最该让位的可再生资源
            //（滑到时重新预开即可），先放它们；正式
            // 播放条与已滑走的保留条不在此动
            for box in shadowRegistry.allBoxes where box.isCandidate {
                box.cancelShadowRetry()
                if box.shadowEngaged {
                    box.releaseShadow(reason: "内存警告")
                }
            }
        }
    }

    /// 首帧撤盖放行（冷启动首条无感播放）：当前条
    /// 盖图撤除时由格子回调，只放行一次——积压的
    /// 整集预下/门控探针、+1/+2 预取、影子预热、
    /// 扩池在此统一启动，并通知 HomeView 放行刷新
    /// 与全量封面预取。首条失败/久无首帧时靠
    /// onAppear 的兜底定时放行，不让后台活永久积压
    private func noteFirstFrameLifted() {
        guard !firstFrameLifted else { return }
        firstFrameLifted = true
        DiaryStore.shared.add(
            "冷启动首帧闸放行：扩池/预取/影子预热启动"
        )
        resolveCache.releaseDeferredWarm()
        prefetchNextAndMaybeLoadMore()
        syncShadowBoxes()
        Task { await widenPool() }
        onFirstFrameLifted()
    }

    /// 挂起条件汇总（修复轮 18）：导航推入子页 /
    /// App 不在前台 / 不在首页标签——任一成立即挂起；
    /// 全不成立才允许播。onDisappear 单独置挂起
    /// （流被切走时 scenePhase 与标签都未变）
    private func updateGate() {
        gate.suspended = navSuspended
            || scenePhase != .active
            || tabSelection.selected != TabSelectionStore.home
        // 同步暂停（下滑换下一条时迅速切页签声音还
        // 在响）：不等 onChange(of: gate.suspended)
        // 下一跳——滑动过渡期激活链/影子接管的
        // await 落地可能插在两跳之间 play() 出声，
        // 且 onChange 里旧版还跳过 shadowEngaged
        // 盒子，正在正式化的下一条恰好漏网。挂起
        // 当刻同步把登记表全部引擎暂停（含影子/
        // 过渡/激活链中；影子 intentToPlay 本为
        // 假、pause 只停软件内核解码推进，回来
        // syncShadowBoxes/接管 play 续上，不伤首
        // 帧待命）；onChange 里再调一次幂等兜底
        if gate.suspended { pauseAllFeedEngines() }
    }

    /// 闸门挂起全引擎暂停：登记表全部盒子无一例
    /// 外（正式条/影子/滑动过渡中正在接管的下一
    /// 条），只靠当前格子 onChange 不可靠——分页
    /// 滑动中 activeId 未落定、格子被回收时出声
    /// 引擎可能不是 isActive 格子
    private func pauseAllFeedEngines() {
        for box in shadowRegistry.allBoxes {
            box.engine.pause()
        }
    }

    private var activeIndex: Int? {
        guard let activeId else { return nil }
        return items.firstIndex { $0.id == activeId }
    }

    /// 官方顺序（抖音 1.0.15）：宿主不洗牌、不按
    /// 已看分组重排，源给什么顺序就播什么顺序；
    /// 换批靠下拉刷新 refresh+seen 由源换，不靠
    /// 宿主打乱。保留函数名作各建池入口的统一收口
    private static func freshOrder(
        _ source: [DramaItem]
    ) -> [DramaItem] {
        source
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
        // 见 body 里的下标判定）
        // 485学官方:只预取下一条
        for offset in [1] {
            if items.indices.contains(index + offset) {
                let ahead = items[index + offset]
                detailCache.prefetch(ahead, provider: provider)
                resolveCache.prefetch(
                    item: ahead, provider: provider,
                    detailCache: detailCache,
                    entry: historyStore.bestProgressEntry(
                        dramaId: ahead.id, title: ahead.title,
                        source: ahead.source.isEmpty
                            ? provider.manifest.id
                            : ahead.source),
                    warmFull: offset == 1
                )
            }
        }
        if hasMore, !loadingMore, index >= items.count - 3,
           inFlightCatalogPage != page + 1
               || inFlightCatalogGeneration != poolGeneration {
            loadingMore = true
            let generation = poolGeneration
            let next = page + 1
            inFlightCatalogPage = next
            inFlightCatalogGeneration = generation
            Task {
                defer {
                    // 换池后旧续拉收尾不许清新池标记
                    if generation == poolGeneration {
                        loadingMore = false
                        if inFlightCatalogPage == next {
                            inFlightCatalogPage = nil
                        }
                    }
                }
                do {
                    let result = try await provider.catalogPage(
                        page: next, category: categoryId,
                        timeout: 20
                    )
                    guard generation == poolGeneration else { return }
                    var seen = Set(items.map(\.id))
                    items.append(contentsOf: result.items.filter {
                        seen.insert($0.id).inserted
                    })
                    page = next
                    hasMore = result.hasMore
                    // 扩池曾因同页在途/失败复位时，
                    // 续拉落地后补扩池（在途标记随
                    // 本任务 defer 清除后扩池才跑）
                    if !poolWidened {
                        Task { await widenPool() }
                    }
                } catch {
                    // 续拉失败保持现状，下次滑动再试
                }
            }
        }
    }

    /// 整池重置（切分类 / 手动刷新换批共用）：旧池
    /// 盒子全部销毁（影子释放 + 引擎关停，2.2.15
    /// A1——盒子按 id 持有，跨池同 id 也不能串用
    /// 旧引擎），新批按官方顺序上池、回第一条
    private func resetPool(with newItems: [DramaItem]) {
        poolGeneration += 1
        // 清旧池分页标记再补 precheck（下方
        // prefetchNextAndMaybeLoadMore）：不清
        // loadingMore 时新池尾部续拉被旧标记堵死
        loadingMore = false
        inFlightCatalogPage = nil
        inFlightCatalogGeneration = -1
        shadowRegistry.disposeAll(shadowReason: "切源换池")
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
        if firstFrameLifted {
            prefetchNextAndMaybeLoadMore()
            Task { await widenPool() }
        }
        syncShadowBoxes()
    }

    /// 首页刷新到货 / 切分类（修复轮 29）：本视图实
    /// 例不重建时 initialItems 会变——同分类的新第
    /// 一页把没见过的按官方顺序并进池尾（模块刚给
    /// 的新剧也进来）；分类变了整表重置到新分类
    /// （防跨分类串池）。手动刷新换批走
    /// refreshGeneration 整池重置，不走并尾
    private func handleFreshInitialItems(_ newItems: [DramaItem]) {
        guard !items.isEmpty else { return }
        if boundCategoryId != categoryId {
            boundCategoryId = categoryId
            resetPool(with: newItems)
            return
        }
        // 同 id 条目字段合并：冷启动旧缓存无短视频
        // 字段（作者/计数全空），刷新到货同 id 时补齐
        let freshById = Dictionary(
            newItems.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        for index in items.indices {
            guard let fresh = freshById[items[index].id],
                  !fresh.author.isEmpty
                    || !fresh.authorAvatar.isEmpty
                    || !fresh.authorSecUid.isEmpty
                    || fresh.commentCount > 0
                    || !fresh.caption.isEmpty else { continue }
            // 空值不覆盖已有真值（源偶发缺字段时
            // 不把头像/secUid 抹掉致作者页变空）
            if !fresh.author.isEmpty {
                items[index].author = fresh.author
            }
            if !fresh.authorAvatar.isEmpty {
                items[index].authorAvatar = fresh.authorAvatar
            }
            if !fresh.authorSecUid.isEmpty {
                items[index].authorSecUid = fresh.authorSecUid
            }
            if !fresh.authorUid.isEmpty {
                items[index].authorUid = fresh.authorUid
            }
            if !fresh.caption.isEmpty {
                items[index].caption = fresh.caption
            }
            if !fresh.awemeId.isEmpty {
                items[index].awemeId = fresh.awemeId
            }
            items[index].likeCount = fresh.likeCount
            items[index].commentCount = fresh.commentCount
            items[index].collectCount = fresh.collectCount
            items[index].shareCount = fresh.shareCount
            items[index].liked = fresh.liked
            items[index].collected = fresh.collected
            items[index].followingAuthor = fresh.followingAuthor
            items[index].musicTitle = fresh.musicTitle
            items[index].musicAuthor = fresh.musicAuthor
            items[index].shareURL = fresh.shareURL
        }
        var seen = Set(items.map(\.id))
        let fresh = newItems.filter {
            seen.insert($0.id).inserted
        }
        guard !fresh.isEmpty else { return }
        items.append(contentsOf: fresh)
        reorderUpcoming()
        if firstFrameLifted {
            prefetchNextAndMaybeLoadMore()
        }
        DiaryStore.shared.add(
            "推荐流并入首页新到货 \(fresh.count) 条，"
                + "池共 \(items.count) 条"
        )
    }

    /// 冷启动扩池（修复轮 29）：后台多拉三页按官方
    /// 顺序并进池子（去重、不洗牌）。池子只来自模
    /// 块列表接口的分页，分页不传 refresh
    private func widenPool() async {
        guard !poolWidened else { return }
        poolWidened = true
        let generation = poolGeneration
        var pulled = 0
        var failed = false
        while hasMore, pulled < 3 {
            guard generation == poolGeneration else { return }
            let next = page + 1
            // 与续拉共用在途页码守门：同页已在拉
            // 就停本次扩池（复位后下次可重试）
            if inFlightCatalogPage == next,
               inFlightCatalogGeneration == generation {
                failed = true
                break
            }
            inFlightCatalogPage = next
            inFlightCatalogGeneration = generation
            let result = try? await provider.catalogPage(
                page: next, category: categoryId, timeout: 20
            )
            if inFlightCatalogPage == next,
               inFlightCatalogGeneration == generation {
                inFlightCatalogPage = nil
            }
            guard generation == poolGeneration else { return }
            guard let result else {
                failed = true
                break
            }
            var seen = Set(items.map(\.id))
            let fresh = result.items.filter {
                seen.insert($0.id).inserted
            }
            items.append(contentsOf: fresh)
            page = next
            hasMore = result.hasMore
            pulled += 1
        }
        // 扩池失败复位：不复位则本池生命周期内
        // 再不扩池、池子一直浅（换池已复位的不动）
        if failed, generation == poolGeneration {
            poolWidened = false
        }
        if pulled > 0 {
            reorderUpcoming()
            prefetchNextAndMaybeLoadMore()
        }
    }

    /// 扩池/并尾后收口（抖音 1.0.15）：宿主不洗
    /// 牌、未播尾部不重排，保源的官方顺序；只把
    /// 影子候选按当前位置重新对齐。保留函数名作
    /// 各并池入口的统一收口
    private func reorderUpcoming() {
        syncShadowBoxes()
    }

    /// 影子调度对齐（2.2.15，A1/A3）：按当前
    /// activeIndex 把登记表与候选面重新对齐——保
    /// 留窗 = 上一条（滑回保留）+ 当前条 + 紧邻两
    /// 条；窗外盒子一律销毁（影子按「已被滑过」释
    /// 放、引擎关停）；当前条只标身份（接管由格子
    /// 的 activateIfNeeded 消费）；+1/+2 标候选并
    /// 直接发起预热——不依赖它们的格子视图是否已
    /// 被 LazyVStack 实例化（治 2.2.14「双影子退化
    /// 成一条半」）；上一条若曾是候选，按候选期结
    /// 束口径收尾。在 activeId 变化、闸门恢复、扩
    /// 池重排、首屏建立时调用，重复调用幂等（预热
    /// 自带 !started/!preheating 守门）
    private func syncShadowBoxes() {
        guard let index = activeIndex else { return }
        var keepIds = Set<String>()
        for offset in [-1, 0, 1, 2]
        where items.indices.contains(index + offset) {
            keepIds.insert(items[index + offset].id)
        }
        for box in shadowRegistry.allBoxes
        where !keepIds.contains(box.item.id) {
            shadowRegistry.dispose(box, shadowReason: "已被滑过")
        }
        if items.indices.contains(index),
           let activeBox = shadowRegistry.existingBox(
               for: items[index].id
           ) {
            activeBox.noteBecameActive()
        }
        for offset in [1, 2]
        where items.indices.contains(index + offset) {
            let ahead = items[index + offset]
            let box = shadowRegistry.box(
                for: ahead, context: shadowContext
            )
            box.noteBecameCandidate(offset: offset)
            // 冷启动首帧闸：撤盖前只登记候选、不预热。
            // 影子引擎只预热 +1（抖音卡顿修复）：+2 只做
            // 详情/地址/整集数据预取，不再开第二个引擎
            // 离屏解码——双影子+当前条三路解码/取流同抢
            // CPU 与带宽，滑动帧率被拖垮；滑到时 +2 变
            // +1 再预热，地址缓存已热、接管不冷
            if firstFrameLifted, offset == 1 {
                box.startPreheat()
            }
        }
        if items.indices.contains(index - 1),
           let prevBox = shadowRegistry.existingBox(
               for: items[index - 1].id
           ) {
            prevBox.noteBecameNeighbor()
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
    /// 紧邻当前条的下一条（修复轮 25）：为真时提前
    /// 装载引擎待命（预热），滑到即播
    let isNext: Bool
    /// 当前条的下下条（2.2.14，根因 3）：影子预开
    /// 覆盖面扩到 +2，与 +1 同口径预开到首帧冻住
    let isNextNext: Bool
    /// 影子盒子（2.2.15，A1）：引擎与全部播放/影子
    /// 状态的持有者，父级按条目 id 分配——本格子只
    /// 负责渲染与手势，视图被 LazyVStack 回收/重建
    /// 时按 id 收养回同一只盒子（引擎、已开流、冻
    /// 结的首帧都在）。候选位判定（isNext/isNext
    /// Next）与预热调度已归父级，格子不再自发预热
    @ObservedObject var box: FeedShadowBox
    /// 盒子的引擎（body 订阅其发布状态用）：与盒子
    /// 同生命周期，init 时从盒子取定
    @ObservedObject var engine: PlaybackEngine
    @ObservedObject var gate: FeedPlaybackGate
    /// 首帧撤盖回调（冷启动首条无感播放）：当前条
    /// 盖图撤除时通知父级放行后台活
    var onCoverLifted: () -> Void = {}
    /// 条目实测尺寸（修复轮 20）：由外层 GeometryReader
    /// 传入，条目内封面 / 双内核表面 / 信息层一律按它
    /// 钉死——旧版各层吃 ZStack 协商尺寸，播放表面的
    /// fitting 尺寸（视频 1080 宽 → ≈540）把整个条目
    /// 撑宽，信息层按撑大后的宽度排版、居中后剧名与
    /// 简介左右出界（2.0.3 图 1，与播放页轮 19 同源）
    let cellSize: CGSize
    var shortVideoMode: Bool = false

    // 推荐流不建小窗桥（小窗规则）：自动小窗只限
    // 播放界面，流内表面传 nil 桥、不建 PiP 控制器，
    // 回桌面绝不弹小窗

    // 盒子状态的转发访问（2.2.15，A1）：渲染与激活
    // 逻辑仍按旧字段名读写，实际存储在盒子里——
    // 格子视图销毁时这些状态随盒子存活，重现时读
    // 到的仍是同一份。drama/chapters/session 格子
    // 只读（写入都在盒子的 attemptActivation 里）
    private var drama: DramaItem { box.drama }
    private var chapters: [ChapterItem] { box.chapters }
    private var session: PlaybackSession? { box.session }
    private var started: Bool {
        get { box.started }
        nonmutating set { box.started = newValue }
    }
    private var activating: Bool {
        get { box.activating }
        nonmutating set { box.activating = newValue }
    }
    private var resolving: Bool {
        get { box.resolving }
        nonmutating set { box.resolving = newValue }
    }
    private var failed: Bool {
        get { box.failed }
        nonmutating set { box.failed = newValue }
    }
    @State private var openingFull = false
    /// 直进播放器等待代次：每次发起 openPlayerDirectly
    /// 等待、滑走都自增，轮询每拍与收尾核对——旧轮询
    /// 迟到不许误杀滑回后新发起的等待、不误报失败
    @State private var openingGeneration = 0
    @State private var shortSheetWasPlaying = false
    /// 长按快进（build259）：触发中标记+序贯手势
    /// 已跟踪，松手/滑走恢复常速
    @State private var boostActive = false
    /// 画面区点按暂停/播放的中央闪现图标（修复轮 28）
    @State private var flashSymbol: String?
    @State private var flashGeneration = 0
    /// 直进播放器失败提示胶囊（等待超时/激活
    /// 失败时闪现，不再收圈静默）
    @State private var openHint: String?
    @State private var openHintGeneration = 0
    @State private var showPlayer = false
    @State private var fullRequest: PlaybackRequest?
    /// 全屏延迟取址（修复轮 26）：openFullScreen 存、
    /// 播放页页内执行
    @State private var pendingFullResolve: (() async -> PlaybackRequest?)?
    /// 成为当前条的时刻（2.2.6 线 1）：影子接管日记
    /// 据此算「滑过去多久画面动起来」——视图级记
    /// 账，留在格子侧，接管时传给盒子的量化函数
    @State private var becameActiveAt: Date?
    /// 盖图撤除状态（修复轮 37）：过渡盖图（上一条
    /// 末帧/本条封面）改绑首帧上屏证据撤除、不再绑
    /// phase == .ready——ready 只说明条目可播，帧可
    /// 能还没上屏，盖图先撤会闪黑、后撤又卡一下。
    /// coverWaitGeneration 作废旧轮询，coverShownAt
    /// 记盖图起始时刻供撤除日记算耗时
    @State private var coverLifted = false
    /// build262 流内弹幕（本源优先/自动适配）
    @EnvironmentObject private var danmakuPreferences:
        DanmakuPreferencesStore
    @StateObject private var danmakuController =
        DanmakuController()
    @State private var danmakuLoadedKey = ""
    /// build263 弹幕延迟加载：待加载键 + 延迟任务
    /// （首帧后/缓冲≥3 秒或起播后 2 秒才真加载，
    /// 不与起播/切条抢主线程与带宽）
    @State private var danmakuPendingKey = ""
    @State private var danmakuDelayTask: Task<Void, Never>?
    /// build262 推荐流灵动岛：只要播放就上岛
    @StateObject private var activityManager =
        PlaybackActivityManager()
    @State private var islandKey = ""
    @State private var coverWaitGeneration = 0
    @State private var coverShownAt: Date?
    init(
        item: DramaItem, provider: ModuleProvider,
        isActive: Bool, isNext: Bool, isNextNext: Bool,
        box: FeedShadowBox,
        gate: FeedPlaybackGate, cellSize: CGSize,
        shortVideoMode: Bool = false,
        onCoverLifted: @escaping () -> Void = {}
    ) {
        self.item = item
        self.provider = provider
        self.isActive = isActive
        self.isNext = isNext
        self.isNextNext = isNextNext
        _box = ObservedObject(wrappedValue: box)
        _engine = ObservedObject(wrappedValue: box.engine)
        _gate = ObservedObject(wrappedValue: gate)
        self.cellSize = cellSize
        self.shortVideoMode = shortVideoMode
        self.onCoverLifted = onCoverLifted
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
    // 安全区底边距随方向实时算（build253 横屏
    // 导航栏修）：旧版进程内静态缓存只算一次，
    // 竖屏首算 34+62 后旋转横屏仍用竖屏值，信息
    // 区避让与横屏底栏对不上、布局跳/挤。现每次
    // body 读 key window 当前 safeAreaInsets
    // （横屏底安全区与竖屏不同），旋转即时跟随；
    // 遍历 connectedScenes 只发生在可见格子
    // body 重算时，量级远小于封面解码，不再为
    // 微优化牺牲方向正确性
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

    var body: some View {
        ZStack {
            Color.black
            // 打底画面：首帧上屏前优先盖上一条末帧
            // （切条末帧交接，用户定不许黑屏/封面；
            // 交接帧须非本条且 15 秒内新鲜，见闸门
            // handoff(for:)），无可用交接帧时用本条
            // 自己的封面——解析中/失败时就是占位画面
            // 出画前盖图在场时打底层同图不重复渲染：
            // 两层同为本条封面整屏图，旧版同时挂两份
            // CoverImageView 全屏解码绘制，纯浪费。
            // 出画后系统内核画面整屏盖住封面（竖屏裁
            // 切铺满），打底层继续挂着只是每帧多合成
            // 一张整屏图+模糊（首页播放卡）——撤掉；
            // 软件内核表面重建瞬间可能露黑，保留打底
            if !started || engine.activeKernel == .software {
                if let handoff = gate.handoff(for: item.id),
                   !coverLifted {
                    // 上一条末帧打底：新条未起播前画面
                    // 连续，不闪黑不闪封面
                    Image(uiImage: handoff)
                        .resizable()
                        .scaledToFill()
                        .frame(width: cellSize.width,
                               height: cellSize.height)
                        .clipped()
                } else if !item.coverURL.isEmpty,
                          !isLandscapeContent {
                    CoverImageView(
                        url: CoverURL.make(item.coverURL),
                        maxPixelSize: 720,
                        priority: isActive ? .userInitiated : .utility
                    )
                    // 封面按条目尺寸钉死（修复轮 20）：不再用
                    // maxWidth/.infinity 吃协商尺寸
                    .frame(width: cellSize.width,
                           height: cellSize.height)
                    .clipped()
                    .coverBlur(source: provider.manifest.id,
                               explore: true)
                } else if !started {
                    // 无封面也绝不纯黑：深色渐变打底
                    LinearGradient(
                        colors: [Color(white: 0.16),
                                 Color(white: 0.05)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(width: cellSize.width,
                           height: cellSize.height)
                }
            }
            // 横屏上下留白直接留黑（2026-12-09），不渲染填充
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
                        muted: engine.effectiveMuted,
                        pipBridge: nil
                    )
                    // 表面重建代次（2.3.3，问题 2）：容器
                    // 脱离 window 时引擎递增代次，强制
                    // SwiftUI 拆除并重建整个表面（新
                    // coordinator、新容器、新 attach），
                    // 容器内重挂修不好的脱钩只能这样修
                    .id(engine.softwareSurfaceEpoch)
                    // 表面按条目尺寸钉死（修复轮 20）：这是
                    // 条目协商宽膨胀的源头——不钉死时条目被
                    // 撑到 ≈540 宽，信息层跟着出界
                    .frame(width: cellSize.width, height: cellSize.height)
                } else {
                    PlayerLayerView(
                        player: engine.player,
                        fit: feedFit,
                        videoSize: engine.presentationSize,
                        pipBridge: nil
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
            // 占位取材：有可用交接帧先盖上一条末帧；
            // 无交接帧时横屏用渐变氛围层（与就绪后
            // 的留边填充一致、不跳变），竖屏用本条
            // 自己的封面
            if started, !coverLifted {
                if let handoff = gate.handoff(for: item.id) {
                    // 上一条末帧盖到本条首帧上屏为止
                    Image(uiImage: handoff)
                        .resizable()
                        .scaledToFill()
                        .frame(width: cellSize.width,
                               height: cellSize.height)
                        .clipped()
                        .allowsHitTesting(false)
                } else if isLandscapeContent {
                    // 横屏无交接帧：渐变打底不纯黑
                    LinearGradient(
                        colors: [Color(white: 0.16),
                                 Color(white: 0.05)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(width: cellSize.width,
                           height: cellSize.height)
                    .allowsHitTesting(false)
                } else if !item.coverURL.isEmpty {
                    CoverImageView(
                        url: CoverURL.make(item.coverURL),
                        maxPixelSize: 720,
                        priority: isActive ? .userInitiated : .utility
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
            // 玻璃胶囊控件，点它与点画面一样直进播放
            // 器模式。剧名过长在控件内横向滚动
            // （跑马灯）。命中落在胶囊横向范围、高扩
            // 到 44（contentShape 钉死），不抢画面区。
            // 短视频模式严格区分：整颗短剧胶囊（剧名/
            // 集数/进全屏）不出现，只留作者文案+关注
            // 评论；失败时只留一颗重试胶囊（无集数）
            if shortVideoMode {
                if failed {
                    VStack(alignment: .leading, spacing: 6) {
                        Spacer()
                        Text("打开失败，重试")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                .black.opacity(0.45), in: Capsule())
                            // 视觉胶囊不变，命中高扩到 44
                            .frame(minHeight: 44)
                            .contentShape(Capsule())
                            .onTapGesture { handleInfoTap() }
                    }
                    .padding(.horizontal, 16)
                    .frame(
                        width: cellSize.width, alignment: .leading)
                    .padding(.bottom, feedBottomInset + 64)
                }
            } else {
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
                        // 首开/切条解析中不转圈（用户定）：
                        // 封面/末帧已盖满屏，信息胶囊只留
                        // 一颗呼吸点示意在加载，不抢画面
                        Circle()
                            .fill(.white.opacity(0.85))
                            .frame(width: 6, height: 6)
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
                .background(.white.opacity(0.08), in: Capsule())
                // 视觉胶囊不变，命中高扩到 44
                .frame(minHeight: 44)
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
            }
            if shortVideoMode {
                ShortVideoOverlay(
                    item: item, provider: provider,
                    bottomInset: feedBottomInset,
                    isActive: isActive,
                    onAuthorSheetChange: { open in
                        // 作者页打开暂停本条（详情播放
                        // 防双声），关闭且仍当前条续播
                        if open {
                            shortSheetWasPlaying = engine.isPlaying
                            engine.pause()
                        } else if shortSheetWasPlaying,
                                  isActive, !gate.suspended {
                            engine.play()
                        }
                    })
            }
            if boostActive {
                Text("\(Int(box.context.settings.boostSpeed))x 快进中")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.55), in: Capsule())
                    .frame(width: cellSize.width,
                           height: cellSize.height,
                           alignment: .top)
                    .padding(.top, 90)
                    .allowsHitTesting(false)
            }
            // build262 流内弹幕渲染（偏好真生效，
            // 与播放页快捷设置同一份同步）
            if isActive, started {
                DanmakuOverlay(
                    engine: engine,
                    controller: danmakuController)
                    .frame(
                        width: cellSize.width,
                        height: cellSize.height)
                    .allowsHitTesting(false)
            }
            // build262 暂停暂停键常驻
            if isActive, started, engine.isPaused,
               !gate.suspended, !showPlayer,
               session != nil {
                Image(systemName: "pause.fill")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .padding(20)
                    .background(.black.opacity(0.35), in: Circle())
                    .frame(
                        width: cellSize.width,
                        height: cellSize.height)
                    .allowsHitTesting(false)
            }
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
                // 单圈统一（用户定）：只出一只圈，不再
                // 圈外套圆底——与播放页加载圈同形，转场
                // 期间两页叠加也不成双圈。不吃点按，
                // 等待期间画面点按照常落到条目手势
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .shadow(color: .black.opacity(0.45), radius: 6)
                    .allowsHitTesting(false)
            }
            if let openHint {
                Text(openHint)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.55), in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { handleSurfaceTap() }
        // 长按快进（build259）：与播放页同口径序贯
        // 手势，长按 0.45 秒触发倍速、松手恢复；
        // simultaneous 不仲裁点按暂停与上下滑切条
        // （移动超 12pt 长按自动失效，滑动优先）
        // build261 真凶修复：259 的序贯 DragGesture
        // (minimumDistance:0) 挂在格子上抢分页
        // ScrollView 的纵向 pan，上下切集消失；260
        // 改窗口 pan 没治到它。改 UIKit 长按旁观：
        // cancelsTouches=false+simultaneous，移动
        // 超 12pt 自行失效，纵向滚动最高优先。
        .background(
            FeedBoostLongPressInstaller(
                onBegan: { beginFeedBoost() },
                onEnded: { endFeedBoost() }
            )
            .allowsHitTesting(false)
        )
        .onChange(of: engine.isPlaying) { _, playing in
            syncFeedIsland(playing: playing)
            loadFeedDanmakuIfNeeded()
        }
        .onChange(of: engine.currentTime) { _, _ in
            loadFeedDanmakuIfNeeded()
            if !islandKey.isEmpty {
                activityManager.update(
                    isPlaying: engine.isPlaying,
                    elapsed: engine.currentTime,
                    duration: engine.duration,
                    episodeLabel: islandEpisodeLabel)
            }
        }
        .onChange(of: showPlayer) { _, shown in
            if shown {
                activityManager.end()
                islandKey = ""
            } else if engine.isPlaying {
                syncFeedIsland(playing: true)
            }
        }
        .onChange(of: gate.suspended) { _, suspended in
            if suspended, !islandKey.isEmpty {
                activityManager.update(
                    isPlaying: false,
                    elapsed: engine.currentTime,
                    duration: engine.duration,
                    episodeLabel: islandEpisodeLabel)
            }
        }
        .onDisappear {
            danmakuDelayTask?.cancel()
            danmakuDelayTask = nil
            danmakuPendingKey = ""
            if !islandKey.isEmpty {
                activityManager.end()
                islandKey = ""
            }
        }
        .onChange(of: box.endedOpenToken) { _, _ in
            // 播完自动进播放界面（build259）
            guard isActive, !showPlayer, !gate.suspended
            else { return }
            openPlayerDirectly()
        }
        .onAppear {
            // 2.2.15：影子预热改由父级按 activeIndex
            // 调度（A3），格子出现不再自发预热；盒子
            // 状态在父级登记表里，视图重建后读到的仍
            // 是同一只盒子，待命影子直接收养回挂
            if isActive, !gate.suspended {
                Task { await activateIfNeeded() }
            }
        }
        .onChange(of: isActive) { _, active in
            if active {
                DiaryStore.shared.add(
                    "上下切集：推荐流切到《\(item.title)》")
                // 接管量化起点（2.2.6 线 1）：成为当前
                // 条的这一刻记下，影子接管日记据此算
                // 「滑过去多久画面动起来」
                becameActiveAt = Date()
                if !gate.suspended {
                    Task { await activateIfNeeded() }
                }
            } else {
                if !islandKey.isEmpty {
                    activityManager.end()
                    islandKey = ""
                }
                // 滑走：在途激活作废（代次自增，旧任务
                // 在 await 后自会收手，其 defer 也随之
                // 失效——激活/解析标记在这里一并复位）；
                // 引擎暂停保留，滑回来直接续放、不重新解析
                box.activationGeneration += 1
                activating = false
                resolving = false
                // 直进播放器的等待随滑走取消，不迟到弹页；
                // 代次自增作废在途轮询，滑回重开新等待后
                // 旧轮询不误杀新等待/不误报失败
                openingGeneration += 1
                openingFull = false
                // 末帧交接（用户定：切视频不许黑屏/
                // 封面）：滑走当刻采末帧存闸门，新条
                // 首帧前盖它、首帧到即撤。采帧异步，
                // 暂停不影响已解码帧的取出
                if started, coverLifted {
                    let captureEngine = engine
                    let captureGate = gate
                    let captureId = item.id
                    Task {
                        if let image = await captureEngine
                            .currentFrameImage() {
                            captureGate.storeHandoff(
                                image, sourceId: captureId
                            )
                        }
                    }
                }
                endFeedBoost()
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
            // 暂停；回来且仍是当前条时恢复播放。影子
            // 的补预热不在这里——闸门恢复时父级会统
            // 一重跑 syncShadowBoxes（2.2.15，A3）
            if suspended {
                if isActive { engine.pause() }
            } else if isActive {
                Task { await activateIfNeeded() }
            }
        }
        .onDisappear {
            // 视图消失 ≠ 影子销毁（2.2.15，A1 治本）：
            // 旧版在这里释放影子（「条目离场」）+ 暂
            // 停 + 2 秒后关停引擎——而 LazyVStack 回
            // 收/重建条目视图是常态，49 秒停留养成的
            // 影子能在落点前 0.3 秒被视图回收当场销
            // 毁（诊断 Q2 实证）。现在引擎与影子状态
            // 归父级登记表按条目 id 持有：视图消失什
            // 么都不拆——仍处候选位的影子休眠保留
            //（引擎、已开流、冻结状态全在），格子重
            // 现时按 id 收养回挂；真正释放只由父级在
            // 退出候选面 / 切源换池 / 内存警告时发
            // 令，引擎关停也只在盒子销毁时发生。本格
            // 子的暂停由闸门挂起与滑走处理器负责，
            // 消失本身不再碰引擎
            // 打开播放页时作废还在加载中的装载（2.2.11）：
            // pause 只停内核，不停恢复链——#23 实证：
            // 推荐流引擎在用户进播放页后链照跑，75 秒
            // 后落失败页，而用户正在看另一集正常播放。
            // 只限 phase == .loading（链可能活着、首帧
            // 未到）：已在播的装载链已闲置，不在此动
            if showPlayer, engine.phase == .loading {
                engine.retireCurrentLoad(reason: "打开播放页")
            }
        }
        .fullScreenCover(isPresented: $showPlayer) {
            if let fullRequest, let session {
                PlayerPage(
                    request: fullRequest, session: session,
                    initialResolve: pendingFullResolve
                )
                .coverSwipeBack()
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
                .coverSwipeBack()
            }
        }
        .onChange(of: showPlayer) { _, shown in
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

    /// 信息区左列可用宽（修复轮 28）：整宽减左右
    /// 边距 32、箭头圆 30 与中间距 10
    private var infoColumnWidth: CGFloat {
        max(80, cellSize.width - 72)
    }

    private var islandEpisodeLabel: String {
        if let label = currentEpisodeLabel, !label.isEmpty {
            return label.hasPrefix("第")
                ? label : "第 \(label) 集"
        }
        return ""
    }

    /// build262 推荐流上岛：只要真在播放就 begin，
    /// 暂停 update 暂停态，滑走/进全屏 end
    private func syncFeedIsland(playing: Bool) {
        guard isActive, started, !showPlayer,
              session != nil else { return }
        let key = drama.id + "|" + islandEpisodeLabel
        if playing {
            if islandKey != key {
                activityManager.attach(engine: engine)
                activityManager.begin(
                    title: drama.title,
                    episodeLabel: islandEpisodeLabel)
                islandKey = key
                DiaryStore.shared.add(
                    "推荐流灵动岛：播放上岛《\(drama.title)》"
                        + islandEpisodeLabel)
            }
            activityManager.update(
                isPlaying: true,
                elapsed: engine.currentTime,
                duration: engine.duration,
                episodeLabel: islandEpisodeLabel)
        } else if !islandKey.isEmpty {
            activityManager.update(
                isPlaying: false,
                elapsed: engine.currentTime,
                duration: engine.duration,
                episodeLabel: islandEpisodeLabel)
        }
    }

    /// build262 流内弹幕加载：当前条起播后按集
    /// 加载（本源优先、无/空自动适配），切集重载。
    /// build263 降载：弹幕关直接返回不拉取；真
    /// 加载延迟到首帧后且缓冲领先≥3 秒、或起播
    /// 后 2 秒（先到为准），不与起播/切条重叠抢
    /// 主线程解析与带宽；滑走取消待加载
    private func loadFeedDanmakuIfNeeded() {
        guard isActive, started, let session,
              engine.isPlaying else { return }
        guard danmakuPreferences.enabled else { return }
        let label = currentEpisodeLabel ?? ""
        let episode = Int(label) ?? session.index + 1
        let key = drama.id + "|" + String(episode)
        guard key != danmakuLoadedKey,
              key != danmakuPendingKey else { return }
        danmakuPendingKey = key
        danmakuDelayTask?.cancel()
        let index = session.index
        danmakuDelayTask = Task { @MainActor in
            let startedAt = Date()
            while !Task.isCancelled {
                // 滑走即弃（盒子活状态，结构体副本的
                // isActive 会陈旧不作数）
                guard box.isActiveItem else {
                    if danmakuPendingKey == key {
                        danmakuPendingKey = ""
                    }
                    return
                }
                let elapsed = Date()
                    .timeIntervalSince(startedAt)
                let bufferedEnough = coverLifted
                    && engine.bufferedLeadSeconds >= 3
                if bufferedEnough || elapsed >= 2 { break }
                try? await Task.sleep(
                    nanoseconds: 200_000_000)
            }
            guard !Task.isCancelled, box.isActiveItem, started,
                  danmakuPendingKey == key,
                  danmakuPreferences.enabled,
                  let session = self.session,
                  session.index == index else {
                if danmakuPendingKey == key {
                    danmakuPendingKey = ""
                }
                return
            }
            danmakuPendingKey = ""
            danmakuLoadedKey = key
            danmakuController.load(
                provider: session.danmakuProvider,
                task: session.danmakuTask(for: index),
                preferences: danmakuPreferences,
                auto: DanmakuController.AutoContext(
                    title: drama.title, episode: episode,
                    localDuration: engine.duration))
        }
    }

    /// 信息区点按：直接进播放器模式（全屏播放页）；
    /// 失败态点按先重试激活
    private func handleInfoTap() {
        openPlayerDirectly()
    }

    /// 首页播放直接播放器模式（用户定）：短剧条目
    /// 点画面/信息胶囊整面直进全屏播放页，不再只
    /// 在流内暂停/播放——进度、seek、倍速、选集
    /// 都在播放器里。会话还没备好（详情/取址在
    /// 途）时先亮等待圈、备好即进，不吞这次点按；
    /// 滑走/失败则收圈放弃，不迟到弹页
    private func openPlayerDirectly() {
        if failed {
            started = false
            Task { await activateIfNeeded() }
            return
        }
        guard !openingFull, !showPlayer else {
            // 已在等待打开：给震动反馈，不静默吞点按
            if openingFull { Haptics.tap() }
            return
        }
        Haptics.tap()
        if session != nil {
            openFullScreen()
            return
        }
        openingGeneration += 1
        let generation = openingGeneration
        openingFull = true
        if !started {
            Task { await activateIfNeeded() }
        }
        Task {
            for _ in 0..<150 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                // 代次不对 = 本轮等待已被滑走/新等待
                // 取代：静默收手，不碰新等待的 openingFull
                guard generation == openingGeneration else {
                    return
                }
                guard openingFull, isActive, !showPlayer else {
                    openingFull = false
                    return
                }
                if failed { break }
                if session != nil {
                    openingFull = false
                    openFullScreen()
                    return
                }
            }
            // 收尾同样核对代次：旧轮询等满/见失败时
            // 新等待可能已在途，不许清它的圈/误报失败
            guard generation == openingGeneration else { return }
            openingFull = false
            // 等满 15 秒仍没备好/激活失败：给失败
            // 提示 + 震动，不再收圈静默（滑走取消
            // 走上面 guard 提前返回，不误报）
            if isActive, !showPlayer {
                Haptics.error()
                showOpenHint("打开失败，点按重试")
            }
        }
    }

    /// 闪现失败提示胶囊，1.6 秒后自动收起；
    /// 代次守门防旧提示的收起误关新提示
    private func showOpenHint(_ text: String) {
        openHintGeneration += 1
        let generation = openHintGeneration
        withAnimation(.easeOut(duration: 0.15)) {
            openHint = text
        }
        Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard generation == openHintGeneration else { return }
            withAnimation(.easeIn(duration: 0.25)) {
                openHint = nil
            }
        }
    }

    /// 中央闪现图标（暂停/播放/等待共用）
    private func flash(_ symbol: String) {
        flashGeneration += 1
        let generation = flashGeneration
        withAnimation(.easeOut(duration: 0.15)) {
            flashSymbol = symbol
        }
        Task {
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard generation == flashGeneration else { return }
            withAnimation(.easeIn(duration: 0.25)) {
                flashSymbol = nil
            }
        }
    }

    /// 画面区点按（build259 老板定）：首页推荐流
    /// 点按暂停/再点继续（短剧与短视频同口径），
    /// 中央闪现图标反馈；进播放界面改走底部信息
    /// 胶囊点按（handleInfoTap）与播完自动进入。
    /// 失败态点按重试激活
    private func handleSurfaceTap() {
        if failed {
            started = false
            Task { await activateIfNeeded() }
            return
        }
        guard started, session != nil else {
            Haptics.tap()
            flash("hourglass")
            if !started {
                Task { await activateIfNeeded() }
            }
            return
        }
        Haptics.tap()
        engine.togglePlayPause()
        if !engine.isPaused { flash("play.fill") }
        DiaryStore.shared.add(
            "推荐流\(engine.isPaused ? "暂停" : "继续播放")："
                + "《\(item.title)》点按切换"
        )
    }

    /// 长按快进开始（build259）：沿用播放页开关与
    /// 倍速设置，未就绪/暂停中不触发
    private func beginFeedBoost() {
        let settings = box.context.settings
        guard settings.longPressBoostEnabled, isActive,
              started, engine.phase == .ready,
              !engine.isPaused, !showPlayer else { return }
        boostActive = true
        Haptics.selection()
        engine.applyTransientRate(Float(settings.boostSpeed))
        DiaryStore.shared.add(
            "推荐流长按快进：《\(item.title)》"
                + "\(Int(settings.boostSpeed))x，松手恢复"
        )
    }

    /// 长按快进结束：恢复常速（只在真正触发过时）
    private func endFeedBoost() {
        guard boostActive else { return }
        boostActive = false
        engine.applyTransientRate(engine.playbackRate)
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
        // 首帧证据已在手（影子/滑回）：同步撤盖，
        // 不进轮询、不闪一帧盖图
        if firstFrameEvidence() {
            coverLifted = true
            coverShownAt = nil
            if isActive { onCoverLifted() }
            return
        }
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
                // 前 1 秒 50 毫秒一拍（首帧多在此窗
                // 到达，撤盖延迟压到一帧量级），之后
                // 150 毫秒省电
                let tick: TimeInterval = waited < 1.0
                    ? 0.05 : 0.15
                try? await Task.sleep(
                    nanoseconds: UInt64(tick * 1_000_000_000)
                )
                waited += tick
                if waited >= 4.0 { break }
            }
            guard generation == coverWaitGeneration,
                  !coverLifted,
                  engine.phase != .failed,
                  engine.phase != .idle else { return }
            let hadEvidence = firstFrameEvidence()
            coverLifted = true
            // 冷启动首帧闸：当前条撤盖即通知父级放行
            // 后台活（超时兜底撤盖同样放行——首条已
            // 在播或已放弃等待，后台活不再抢首帧）
            if isActive { onCoverLifted() }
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
        // 全屏盖守卫（2.2.16）：本条的全屏播放页还开
        // 着时，条目引擎不许自行续播/激活。旧版所有
        // 入口（闸门恢复、onAppear、成为当前条）都不
        // 看盖子——回前台时闸门一恢复，本函数就在盖
        // 子底下续播：先 syncFromHistory 对齐到与播放
        // 页同一集同一进度，两个引擎叠播成双声道
        //（诊断 §2.3）。播放页关闭回来的续播走
        // onChange(of: showPlayer) 的 !shown 分支，那
        // 时 showPlayer 已为假、不受本守卫影响；用户
        // 在盖子底下点不到本条，手势重试入口同理不
        // 受影响。守卫命中且引擎竟在出声时，先把它按
        // 回暂停并留痕（打开盖子时 openFullScreen 已
        // 暂停过，这里是兜底）
        if showPlayer {
            if engine.isPlaying {
                engine.pause()
                DiaryStore.shared.add(
                    "推荐流：《\(item.title)》全屏播放页开着，"
                        + "条目引擎保持暂停（防双声道）"
                )
            } else if started, engine.phase == .ready {
                DiaryStore.shared.add(
                    "推荐流：《\(item.title)》全屏播放页开着，"
                        + "条目续播已拦截（防双声道）"
                )
            }
            return
        }
        // 闸门守卫（离开首页声音还在响）：入口统一
        // 查挂起——调用方虽各有检查，但激活链内有
        // 多处 await（等预热/取址/重试退避），等待
        // 期间切走页签，落地后旧版照样 play() 出
        // 声。挂起时先把引擎按回暂停再收手；回首页
        // 闸门恢复会重新激活续播，策略不变
        if gate.suspended {
            engine.pause()
            return
        }
        // 影子自愈取消（2.2.6 线 4）：正式激活开始 =
        // 接管，待重试作废——激活路径自己会处理失败
        // 态整段重来，不需要影子再补一发
        box.cancelShadowRetry()
        // 预热在途先等它落地（修复轮 29）：旧版在预热
        // 还在拉详情/取址时就整段重启、代次自增把在
        // 途预热作废、取址白做一遍——快滑时几乎每条
        // 都撞上，画面长时间停在封面。等预热跑完，
        // 下方按引擎实际状态决策：已装载待命的直接
        // play()，预热失败已复位 started 的照常整段
        // 激活，不再有重复劳动。2.2.15 起预热在盒子
        // 里（父级调度），等待对象换成盒子的任务句柄
        if let preheatTask = box.preheatTask {
            // isActive 是视图结构体副本、滑走后不更新，
            // 复检必须查盒子活状态 + 激活代次
            let generationBeforeWait = box.activationGeneration
            await preheatTask.value
            box.preheatTask = nil
            // 快滑竞态：等预热期间已被滑走的条目不许
            // 落地 play() 抢声音/取流（激活复检）
            guard box.isActiveItem,
                  box.activationGeneration == generationBeforeWait
            else { return }
            if gate.suspended {
                engine.pause()
                return
            }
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
                let takingOverShadow = box.shadowEngaged
                let shadowWasReady = box.shadowReady
                if takingOverShadow {
                    box.shadowEngaged = false
                    engine.feedShadowPreheatNeedsFrame = false
                    box.shadowReady = false
                    box.shadowWaitTask?.cancel()
                    box.shadowWaitTask = nil
                }
                // build263：激活 play 前无条件解静音，
                // 不再被 takingOverShadow 守门——影子
                // 身份已被 noteShadowCacheMiss/
                // releaseShadow 先摘掉时旧版整段无声
                engine.setMuted(false)
                let indexBeforeSync = session?.index
                // 影子首帧已冻结在表面：盖图当刻撤除，
                // 不等轮询——滑到即画面，零封面零黑屏
                if takingOverShadow, shadowWasReady,
                   !coverLifted {
                    coverLifted = true
                    coverWaitGeneration += 1
                    coverShownAt = nil
                    onCoverLifted()
                }
                box.syncFromHistory()
                // 盖图未撤时补上首帧等待（修复轮 37）：
                // 预热装载 / 挂起恢复走的都是这条续放
                // 路，整段激活的武装点覆盖不到
                if !coverLifted { armFirstFrameWait() }
                // 出声仲裁（2.2.16 补，格子侧）：续播/
                // 影子接管出声前先 claim——本支正是全屏
                // 盖关闭（!shown）回来续播的落点：小窗
                // 还开着（KeepAlive 托管的播放页引擎还
                // 在出声）时直接 play 就是双声道，先把
                // 对方暂停。syncFromHistory 若切了集，
                // 其异步装载（autoplay: true）落地出声
                // 在本行之后，同一 claim 已先行暂停对
                // 方，不另设点
                // 等预热期间切走页签：不许落地出声
                if gate.suspended {
                    engine.pause()
                    return
                }
                // 首页播放自动退小窗保存进度（用户定）：续播出声前先退托管小窗
                PlaybackKeepAlive.shared.retireAdoptedPiPForHomePlayback(excluding: engine)
                engine.claimAudibleFocus()
                PlaybackEngine.ensureAudioSessionActive(
                    reason: "推荐流接管")
                DiaryStore.shared.add(
                    "推荐流激活声音：《\(item.title)》"
                        + engine.mutedStateDescription)
                engine.play()
                // 内嵌单集会话接管后后台升级完整选集
                if box.previewOnlySession,
                   let chapter = chapters.first {
                    box.upgradePreviewSessionInBackground(
                        chapter: chapter
                    )
                }
                if takingOverShadow, shadowWasReady,
                   session?.index == indexBeforeSync {
                    box.logShadowTakeover(
                        since: becameActiveAt ?? Date()
                    )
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
        if box.shadowEngaged {
            box.shadowEngaged = false
            engine.feedShadowPreheatNeedsFrame = false
            box.shadowReady = false
            box.shadowWaitTask?.cancel()
            box.shadowWaitTask = nil
        }
        // build263：整段激活装载前无条件解静音
        // （attemptActivation 出声准备还会再对齐
        // 并落声音状态日记）
        engine.setMuted(false)
        box.activationGeneration += 1
        let generation = box.activationGeneration
        started = true
        failed = false
        resolving = true
        // 盖图按本次装载重新武装（修复轮 37）：从这
        // 一刻起计盖图耗时，等首帧证据撤除。表面上
        // 已有帧（滑回/重试）时不重新盖——盖回去就
        // 是闪封面
        if !firstFrameEvidence() {
            coverLifted = false
            coverShownAt = Date()
        }
        armFirstFrameWait()
        defer {
            if generation == box.activationGeneration {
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
                guard generation == box.activationGeneration
                else { return }
                DiaryStore.shared.add(
                    "推荐流激活重试：《\(item.title)》"
                        + "第 \(attempt) 次尝试"
                )
            }
            let outcome = await box.attemptActivation(
                generation: generation, autoplay: true
            )
            switch outcome {
            case .loaded, .deferred:
                return
            case .failed:
                guard generation == box.activationGeneration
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

    // 激活尝试 / 影子预热 / 影子释放 / 引擎接线 /
    // 历史对齐等方法已于 2.2.15 迁入 FeedShadowBox
    //（A1：状态与引擎归父级登记表按条目 id 持有），
    // 本格子只剩渲染、手势、盖图与整段激活编排

    /// 点条目进全屏：会话共用同一个，进度与选集状态
    /// 无缝接续。延迟首播（修复轮 26）：旧版先在流内
    /// 等取址完才推页、点开先卡几秒；现占位先进页，
    /// 以流内当前集/当前进度重新取址在页内完成（签
    /// 名地址新鲜度与详情页点播同口径），取不到时播
    /// 放页出失败页、不再回流内弹「打开失败」
    private func openFullScreen() {
        guard let session else { return }
        // 推页前先收首页等待圈：播放页自带单圈加载，
        // 转场期间两圈同屏即双圈
        openingFull = false
        engine.pause()
        // 播完自动进入时进度在片尾：回退 1 秒内，
        // 播放页续播同集并由其连播逻辑接后续，
        // 不拿片尾位置取址
        let rawPosition = engine.currentTime
        let position = engine.duration > 2
            ? min(rawPosition, engine.duration - 1)
            : rawPosition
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

/// 长按快进旁观手势（build261）：UILongPress 挂
/// 格子宿主视图，只旁观不拦截——cancelsTouches
/// =false、与一切手势 simultaneous、allowable
/// Movement=12（滑动即失效），分页 ScrollView
/// 上下切集不受任何影响。
private struct FeedBoostLongPressInstaller:
    UIViewRepresentable {
    var onBegan: () -> Void
    var onEnded: () -> Void
    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }
    func makeUIView(context: Context) -> UIView {
        let v = UIView(frame: .zero)
        v.isUserInteractionEnabled = false
        DispatchQueue.main.async {
            context.coordinator.install(from: v)
        }
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {
        context.coordinator.parent = self
        DispatchQueue.main.async {
            context.coordinator.install(from: v)
        }
    }
    final class Coordinator: NSObject,
        UIGestureRecognizerDelegate {
        var parent: FeedBoostLongPressInstaller
        private weak var installedOn: UIView?
        init(parent: FeedBoostLongPressInstaller) {
            self.parent = parent
        }
        func install(from view: UIView) {
            guard let host = view.superview,
                  installedOn !== host else { return }
            installedOn = host
            let lp = UILongPressGestureRecognizer(
                target: self, action: #selector(handle(_:)))
            lp.minimumPressDuration = 0.45
            lp.allowableMovement = 12
            lp.cancelsTouchesInView = false
            lp.delegate = self
            host.addGestureRecognizer(lp)
        }
        @objc private func handle(
            _ lp: UILongPressGestureRecognizer) {
            switch lp.state {
            case .began: parent.onBegan()
            case .ended, .cancelled, .failed:
                parent.onEnded()
            default: break
            }
        }
        func gestureRecognizer(
            _ g: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other:
                UIGestureRecognizer) -> Bool { true }
    }
}
