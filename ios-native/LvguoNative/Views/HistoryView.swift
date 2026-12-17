import SwiftUI

/// 历史页：当前模块的观看记录——搜索 + 今天/昨天/更早
/// 分段的海报网格（封面 2:3、集数进度条、「看到第 X 集 /
/// 共 Y 集」文案、来源标签），点条目进详情页，封面按钮
/// 直接续播。锁定模式（lockedFavoritesOnly）为收藏页签，
/// 只显示收藏；历史页签显示全部。
struct HistoryView: View {
    @EnvironmentObject private var moduleStore: ModuleStore
    @EnvironmentObject private var historyStore: HistoryStore
    @EnvironmentObject private var settings: SettingsStore
    @State private var notice: String?
    /// toast 序号：同文案连点重新呈现/计时
    @State private var noticeSeq = 0
    @State private var playRequest: PlaybackRequest?
    @State private var playSession: PlaybackSession?
    /// 续播的延迟取址（修复轮 26）：resumeStation
    /// 存、播放页页内执行
    @State private var pendingResumeResolve: (() async -> PlaybackRequest?)?
    @State private var resumingStationId: String?
    @State private var showPlayer = false
    @State private var webTarget: WebPlaybackTarget?
    @State private var query = ""
    /// 收藏锁定模式（2.2.21）：true = 收藏页签，只显
    /// 示收藏；false = 历史页签，显示全部。默认 false，
    /// 历史页签与「我的」里的观看记录入口都不用传参
    let lockedFavoritesOnly: Bool
    /// 合并模式（底栏收藏位）：页内分段切收藏/历史，
    /// 默认收藏
    let merged: Bool
    @State private var showFavorites = true

    init(lockedFavoritesOnly: Bool = false, merged: Bool = false) {
        self.lockedFavoritesOnly = lockedFavoritesOnly
        self.merged = merged
    }

    private var favoritesOnly: Bool {
        merged ? showFavorites : lockedFavoritesOnly
    }

    var body: some View {
        NavigationStack {
            stationContent
            // notice 改底部 toast 不挡触摸、定时
            // 清除：旧版顶部红字常驻不消失
            .overlay(alignment: .bottom) {
                if let notice {
                    Text(notice)
                        .font(.footnote)
                        .padding(12)
                        .glassEffect(
                            .regular.tint(.red.opacity(0.08)),
                            in: RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: noticeSeq)
            .task(id: noticeSeq) {
                guard notice != nil else { return }
                let seq = noticeSeq
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled, seq == noticeSeq else { return }
                notice = nil
            }
            // 切源清旧提示，不串到新源页面
            .onChange(of: moduleStore.currentSourceId) { _, _ in
                notice = nil
            }
            .navigationTitle(favoritesOnly ? "收藏" : "历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if merged {
                    ToolbarItem(placement: .principal) {
                        Picker("收藏历史", selection: $showFavorites) {
                            Text("收藏").tag(true)
                            Text("历史").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 160)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        // 清空只清当前模块（绝不能走全清，
                        // 会误删其他源的历史）；锁定模式下
                        // 语义是取消收藏、不是删记录
                        if favoritesOnly {
                            Button("清空当前源收藏", role: .destructive) {
                                clearCurrentFavorites()
                            }
                        } else {
                            Button("清空当前源历史", role: .destructive) {
                                // 自有同步墓碑：删除须留痕，
                                // 否则启用同步后被其他设备复活
                                OwnSyncCoordinator.shared.noteDeleted(
                                    dramaIds: historyStore.entries
                                        .filter {
                                            $0.source
                                                == moduleStore.currentSourceId
                                        }
                                        .map { $0.dramaId }
                                )
                                historyStore.clear(source: moduleStore.currentSourceId)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("更多操作")
                }
            }
            .fullScreenCover(isPresented: $showPlayer) {
                if let playRequest {
                    PlayerPage(
                        request: playRequest, session: playSession,
                        initialResolve: pendingResumeResolve
                    )
                } else {
                    // 兜底（修复轮 16）：
                    // 地址没准备好时不留空白盖
                    ContentUnavailableView {
                        Label("没能打开播放", systemImage: "play.slash")
                    } description: {
                        Text("播放地址没有准备好，请关闭后重试。")
                    } actions: {
                        Button("关闭") { showPlayer = false }
                    }
                }
            }
            .fullScreenCover(item: $webTarget) { target in
                WebPlaybackView(target: target)
            }
        }
    }

    private enum Period: String, CaseIterable {
        case today = "今天"
        case yesterday = "昨天"
        case earlier = "更早"
    }

    /// 一次分桶（批次 B）：今天/昨天边界只算一次，
    /// 不再每条记录重建 Calendar 与 startOfDay，
    /// 也不再按时段把 visible 反复 filter 三遍
    private func grouped(
        _ visible: [StationHistoryEntry]
    ) -> [(period: Period, rows: [StationHistoryEntry])] {
        let calendar = Calendar.current
        let startToday = calendar.startOfDay(for: Date())
        let startYesterday = calendar.date(
            byAdding: .day, value: -1, to: startToday
        ) ?? startToday
        var buckets: [Period: [StationHistoryEntry]] = [:]
        for entry in visible {
            let period: Period = entry.updatedAt >= startToday
                ? .today
                : (entry.updatedAt >= startYesterday ? .yesterday : .earlier)
            buckets[period, default: []].append(entry)
        }
        return Period.allCases.compactMap { period in
            buckets[period].map { (period: period, rows: $0) }
        }
    }

    private func sourceName(_ sourceId: String) -> String {
        moduleStore.modules.first { $0.id == sourceId }?.name ?? sourceId
    }

    /// 当前站源名（2.3.1）：跟随当前模块；没有可用
    /// 模块时落到「站源」，不留空名
    private var currentStationName: String {
        moduleStore.currentModule?.name ?? "站源"
    }

    /// 按当前源过滤（2.3.1）：站源只显示当前模块的
    /// 条目；没有当前模块时不过滤（全部显示，点进
    /// 去按条目提示模块不在）
    private func matches(
        _ entry: StationHistoryEntry, keyword: String
    ) -> Bool {
        if !moduleStore.currentSourceId.isEmpty,
           entry.source != moduleStore.currentSourceId {
            return false
        }
        // 收藏过滤（2.2.21）：锁定模式只显示收藏，
        // 与按源分开叠加生效；历史模式不过滤，显示全部
        if favoritesOnly, !entry.favorite {
            return false
        }
        if keyword.isEmpty { return true }
        return entry.title.lowercased().contains(keyword)
            || sourceName(entry.source).lowercased().contains(keyword)
    }

    /// 清空当前源收藏：只取消收藏标记，不删记录
    private func clearCurrentFavorites() {
        for entry in historyStore.entries
        where entry.source == moduleStore.currentSourceId
            && entry.favorite {
            historyStore.setFavorite(dramaId: entry.dramaId, favorite: false)
        }
    }

    @ViewBuilder
    private var stationContent: some View {
        VStack(spacing: 12) {
            searchField
            stationGrid
        }
        .onAppear {
            // 打开历史增量拉（159，自带节流）
            Task { @MainActor in
                await OwnAccountStore.shared.pullIncremental(
                    historyStore: historyStore)
            }
            // 历史封面预取（修复轮 15，F4；批次 B 收窄）：
            // 只预取当前源（锁定模式再只取收藏）的封面，
            // 不再把其他源的封面也全量拉一遍
            // 只预取首屏窗口 42 张：旧版全量条目
            // （可达上千）低优先排队长驻闸门，后续
            // 网格封面预取全排在它后面
            CoverImageCache.prefetch(
                urls: Array(
                    historyStore.entries.lazy.filter {
                        (moduleStore.currentSourceId.isEmpty
                            || $0.source
                                == moduleStore.currentSourceId)
                            && (!favoritesOnly || $0.favorite)
                    }.compactMap { CoverURL.make($0.coverURL) }
                        .prefix(42)
                )
            )
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜片名、来源", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(minHeight: 44)
        // 内容层搜索框不用液态玻璃（玻璃只留浮层）：
        // 次级底色 + 细描边，观感仍是原生搜索框
        .background(
            Color.primary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .padding(.horizontal)
    }

    @ViewBuilder
    private var stationGrid: some View {
        let keyword = query
            .trimmingCharacters(in: .whitespaces).lowercased()
        let visible = historyStore.entries.filter {
            matches($0, keyword: keyword)
        }
        if visible.isEmpty {
            if favoritesOnly {
                ContentUnavailableView(
                    "暂无收藏",
                    systemImage: "star",
                    description: Text("「\(currentStationName)」还没有收藏的剧。在详情页点星标收藏。")
                )
            } else if !historyStore.entries.contains(
                where: { $0.source == moduleStore.currentSourceId }
            ) {
                ContentUnavailableView(
                    "「\(currentStationName)」还没有观看记录",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("从「\(currentStationName)」看过的剧会出现在这里。")
                )
            } else {
                ContentUnavailableView(
                    "没有匹配的观看记录",
                    systemImage: "magnifyingglass",
                    description: Text("换个关键词试试。")
                )
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(grouped(visible), id: \.period.rawValue) { period, rows in
                        VStack(alignment: .leading, spacing: 10) {
                                Text(period.rawValue)
                                    .font(.headline)
                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 104), spacing: 12)],
                                    spacing: 14
                                ) {
                                    ForEach(rows) { entry in
                                        NavigationLink {
                                            stationDestination(entry)
                                        } label: {
                                            HistoryPosterCell(
                                                entry: entry,
                                                sourceName: sourceName(entry.source),
                                                resuming: resumingStationId == entry.dramaId,
                                                onResume: { resumeStation(entry) }
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            Button {
                                                historyStore.setFavorite(
                                                    dramaId: entry.dramaId,
                                                    favorite: !entry.favorite
                                                )
                                            } label: {
                                                Label(
                                                    entry.favorite
                                                        ? "取消收藏" : "收藏",
                                                    systemImage: entry.favorite
                                                        ? "star.slash" : "star"
                                                )
                                            }
                                            Button("删除记录", role: .destructive) {
                                                OwnSyncCoordinator.shared
                                                    .noteDeleted(
                                                        dramaIds: [entry.dramaId]
                                                    )
                                                historyStore.remove(dramaId: entry.dramaId)
                                            }
                                        }
                                    }
                                }
                            }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 16)
            }
            // 切源回顶（2.3.1）：源一切换即重建滚动容器、回到顶部
            .id("history-station-\(moduleStore.currentSourceId)")
        }
    }

    /// 历史条目直接续播（修复轮 26）：先取详情定续播
    /// 集与会话（快），媒体取址进播放页后再做（延迟
    /// 首播），不必先进详情页再点一次继续播放
    private func showNotice(_ text: String) {
        noticeSeq += 1
        notice = text
    }

    private func resumeStation(_ entry: StationHistoryEntry) {
        // 已有续播在途时点别的条目给提示：旧版
        // 静默吞掉，看起来像按钮没反应
        guard resumingStationId == nil else {
            showNotice(resumingStationId == entry.dramaId
                ? "正在打开《\(entry.title)》，请稍候"
                : "正在打开上一部，请稍候")
            return
        }
        guard let provider = moduleStore.provider(for: entry.source) else {
            showNotice("源模块未安装或已停用，无法续播")
            return
        }
        resumingStationId = entry.dramaId
        Task {
            defer { resumingStationId = nil }
            // 继续播放前增量拉（159）：拉完重读条目，
            // 最后观看决定续播集/位置
            await OwnAccountStore.shared.pullIncremental(
                historyStore: historyStore, force: true)
            var entry = entry
            if let fresh = historyStore.entry(
                forDramaId: entry.dramaId) {
                entry = fresh
            }
            guard let detail = try? await provider.detail(
                sourceId: entry.resolvedSourceId
            ), !detail.chapters.isEmpty else {
                showNotice("详情加载失败，请重试")
                return
            }
            // 对号校验（修复轮 29）：模块返回的剧与点
            // 的条目对不上（返回里带了可核对的 id 且
            // 明确不是本条）就不许播——宁可拦下提示，
            // 不再默默播成别的剧；核对材料记日记供定案
            let returnedKey = detail.drama.sourceId.isEmpty
                ? detail.drama.id : detail.drama.sourceId
            if !returnedKey.isEmpty,
               returnedKey != entry.resolvedSourceId,
               returnedKey != entry.dramaId {
                DiaryStore.shared.add(
                    "历史续播被拦下：点的是《\(entry.title)》"
                        + "（dramaId \(entry.dramaId)，"
                        + "查找 id \(entry.resolvedSourceId)），"
                        + "模块返回《\(detail.drama.title)》"
                        + "（\(returnedKey)），对不上"
                )
                showNotice("这部剧的详情对不上，已取消续播")
                return
            }
            let drama = StationPlaybackFactory.mergedDrama(
                detail: detail.drama, fallback: entry.dramaItem
            )
            let chapters = detail.chapters
            let index = StationPlaybackFactory.resumeIndex(
                chapters: chapters, entry: entry
            )
            let start = StationPlaybackFactory.resumeStart(
                chapters: chapters, index: index, entry: entry
            )
            // 网页播放源（爱优腾）续播走官方网页，
            // 不进原生播放页取流报「没有可播放的地
            // 址」（170 真机日记 #430）
            if provider.manifest.hasOffHostPlayback {
                do {
                    let plan = try await provider.resolveMedia(
                        drama: drama, chapter: chapters[index],
                        index: index, total: chapters.count)
                    if plan.lockedInfo != nil {
                        showNotice("该集已锁定")
                        return
                    }
                    guard let ext = plan.external,
                          var target = WebPlaybackTarget.make(
                            provider: provider, ext: ext,
                            title: "\(drama.title) · "
                                + chapters[index].episodeLabel)
                    else {
                        showNotice(
                            "源没有返回可打开的播放地址")
                        return
                    }
                    DiaryStore.shared.add(
                        "历史续播内嵌网页播放：《\(drama.title)》"
                        + "第 \(chapters[index].episodeLabel) 集")
                    // 截流换原生播放页（179）：续播点
                    // 用历史 resumeStart，真会话写
                    // 进度；上下集/选集/刷新同详情页
                    // 口径关掉（重取址只回 external）
                    target.historyStart = start
                    target.onCaptured = { [self] request in
                        let session = StationPlaybackFactory
                            .makeSession(
                                provider: provider,
                                drama: drama,
                                chapters: chapters,
                                startIndex: index,
                                historyStore: historyStore,
                                settings: settings)
                        session.canNext = false
                        session.canPrevious = false
                        session.episodeLabels = []
                        session.onNext = nil
                        session.onPrevious = nil
                        session.onSelectEpisode = nil
                        session.onRefresh = nil
                        session.onPrefetchEpisode = nil
                        playRequest = request
                        playSession = session
                        pendingResumeResolve = nil
                        // 双 cover 先撤网页页再呈现
                        // 原生页，避免呈现位冲突
                        webTarget = nil
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 0.4
                        ) {
                            guard webTarget == nil
                            else { return }
                            showPlayer = true
                        }
                    }
                    notice = nil
                    webTarget = target
                } catch {
                    showNotice(error.localizedDescription)
                }
                return
            }
            let session = StationPlaybackFactory.makeSession(
                provider: provider, drama: drama, chapters: chapters,
                startIndex: index, historyStore: historyStore,
                settings: settings
            )
            playSession = session
            playRequest = PlaybackRequest(
                url: nil,
                title: "\(drama.title) · \(chapters[index].episodeLabel)",
                startPosition: start,
                sourceId: provider.manifest.id
            )
            pendingResumeResolve = {
                await StationPlaybackFactory.resolveRequest(
                    provider: provider, drama: drama, chapters: chapters,
                    index: index, startPosition: start, session: session
                )
            }
            // 成功打开播放页清旧提示
            notice = nil
            showPlayer = true
        }
    }

    @ViewBuilder
    private func stationDestination(_ entry: StationHistoryEntry) -> some View {
        if let provider = moduleStore.provider(for: entry.source) {
            DramaDetailView(provider: provider, item: entry.dramaItem)
        } else {
            ContentUnavailableView(
                "源模块未安装或已停用",
                systemImage: "puzzlepiece.extension",
                description: Text("「\(sourceName(entry.source))」不在了，装回来才能接着看。")
            )
            .navigationTitle(entry.title)
        }
    }
}

/// 历史海报格，对齐 Flutter _HistoryPoster：封面 2:3、
/// 底部集数进度条、标题、进度文案、来源标签。
private struct HistoryPosterCell: View {
    @EnvironmentObject private var appearance: AppearanceStore
    let entry: StationHistoryEntry
    let sourceName: String
    /// 继续播放控件（修复轮 26）：有 onResume 时封面
    /// 右下角出按钮，点按直接续播，不必先进详情页
    var resuming: Bool = false
    var onResume: (() -> Void)? = nil

    private var progress: Double {
        guard entry.totalEpisodes > 0 else { return 0 }
        let episodeNumber = entry.episodeNumber
        return min(1, Double(episodeNumber) / Double(entry.totalEpisodes))
    }

    private var caption: String {
        let episodeNumber = entry.episodeNumber
        if entry.finished,
           entry.totalEpisodes <= 0 || episodeNumber >= entry.totalEpisodes {
            return "已看完"
        }
        if entry.totalEpisodes > 0 {
            return "看到第 \(episodeNumber) 集 / 共 \(entry.totalEpisodes) 集"
        }
        return "看到第 \(episodeNumber) 集"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottom) {
                // 同首页格（修复轮 31 改 CoverFrame）：2:3
                // 定死 + 图层强制裁切，防横版封面串格；
                // 外层 ZStack 只叠进度条与收藏角标，尺寸
                // 由 CoverFrame 决定（旧外层 aspectRatio 撤）
                CoverFrame(coverURL: entry.coverURL, cornerRadius: 10)
                    .coverBlur(source: entry.source, explore: false)
                if entry.totalEpisodes > 0 {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.white.opacity(0.35))
                            Rectangle()
                                // 修复轮 27：进度条改跟随主题色
                                .fill(appearance.themeColor.seed)
                                .frame(width: proxy.size.width * progress)
                        }
                    }
                    .frame(height: 3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            // 收藏角标（修复轮 27）：已收藏的封面右上角
            // 一颗主题色星
            .overlay(alignment: .topTrailing) {
                if entry.favorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(appearance.themeColor.seed)
                        .padding(5)
                        .background(.black.opacity(0.45), in: Circle())
                        .padding(5)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let onResume {
                    Button(action: onResume) {
                        Group {
                            if resuming {
                                ProgressView().tint(.white)
                            } else {
                                // 优化轮 ⑱（用户点名）：继续
                                // 播放按钮由播放三角图标改成
                                // 文字「继续播放」胶囊
                                Text("继续播放")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())
                        // 命中区补到 44（胶囊视觉不变，
                        // 透明边距吃点按），防误触进详情
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(2)
                }
            }
            Text(entry.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(.primary)
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(sourceName)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                // 来源标签是内容层小标签，不用液态玻璃
                // （批次 B：玻璃只留浮层），次级底色即可
                .background(
                    Color.primary.opacity(0.08), in: Capsule()
                )
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        // 整格可点：短标题右侧/标签下方空白旧版
        // 落在 NavigationLink 命中区外，点了没反应
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topLeading)
        .contentShape(Rectangle())
    }
}
