import SwiftUI

/// 历史页：站源/文件源分段切换（v2.0.0 定版的信息架构）。
/// 站源侧照搬 Flutter history_page.dart：搜索 + 来源筛选片 +
/// 今天/昨天/更早 分段的海报网格（封面 2:3、集数进度条、
/// 「看到第 X 集 / 共 Y 集」文案、来源标签），点条目进详情页，
/// 由详情页的「继续播放」按集号定位续播集——Flutter 就是这个
/// 流程。旧版在这里拿迁移来的数组下标直接定位并直接取址播放，
/// 集号与下标对不上时误报「这一集已经不存在了」，已废除。
/// 修复轮 26（用户定）：站源历史按源分开显示、不再混排
/// （无「全部来源」档，选哪个源只显示哪个源）；每个条目
/// 封面带「继续播放」按钮，点按直接续播进播放页。
/// 文件侧保持记录列表 + 按定位符重新取址续播。
/// 2.2.21（用户定）：本页与收藏页签共用同一结构——
/// 锁定模式（lockedFavoritesOnly）只显示收藏、不分
/// 来源、没有开关；历史页签恒显示全部（修复轮 27
/// 的「只显示收藏」开关已删，用户定「历史签页还在
/// 全部显示」）。
struct HistoryView: View {
    @EnvironmentObject private var moduleStore: ModuleStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var historyStore: HistoryStore
    @EnvironmentObject private var fileStore: FileSourceStore
    @EnvironmentObject private var settings: SettingsStore

    /// 跟随的源类（2.3.1）：删掉本站的分段切换，
    /// 跟首页同款口径走资源页「设为当前」的统一当前
    /// （最后设的那类赢）；锁定模式（收藏页）同样走它
    private var sourceKind: SourceKind {
        settings.homeFollowKind == "file" ? .file : .station
    }
    @State private var notice: String?
    @State private var resumingId: String?
    @State private var playRequest: PlaybackRequest?
    @State private var playSession: PlaybackSession?
    /// 站源续播的延迟取址（修复轮 26）：resumeStation
    /// 存、播放页页内执行；文件续播置空
    @State private var pendingResumeResolve: (() async -> PlaybackRequest?)?
    @State private var resumingStationId: String?
    @State private var showPlayer = false
    @State private var query = ""
    /// 收藏锁定模式（2.2.21）：true = 收藏页签，只显
    /// 示收藏；false = 历史页签，显示全部。默认 false，
    /// 历史页签与「我的」里的观看记录入口都不用传参
    let lockedFavoritesOnly: Bool

    init(lockedFavoritesOnly: Bool = false) {
        self.lockedFavoritesOnly = lockedFavoritesOnly
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                }
                if sourceKind == .station {
                    stationContent
                } else {
                    fileList
                }
            }
            .navigationTitle(lockedFavoritesOnly ? "收藏" : "历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        // 清空只清当前源（2.3.1）：站源调按源
                        // 清、文件调按源清，绝不能走全清（会
                        // 误删其他源的历史）；锁定模式下语义
                        // 是取消收藏、不是删记录
                        if lockedFavoritesOnly {
                            Button("清空当前源收藏", role: .destructive) {
                                clearCurrentFavorites()
                            }
                        } else if sourceKind == .station {
                            Button("清空当前源历史", role: .destructive) {
                                historyStore.clear(source: moduleStore.currentSourceId)
                            }
                        } else {
                            Button("清空当前文件源记录", role: .destructive) {
                                fileStore.clearProgress(sourceId: currentFileSourceId)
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
                    // 兜底（修复轮 16，同云盘播放链）：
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
        }
    }

    // MARK: - 站源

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

    /// 当前文件源 id（2.3.1）：currentSourceId 为空
    /// 时按 currentSource 的回落口径取第一个现存源
    private var currentFileSourceId: String {
        fileStore.currentSourceId.isEmpty
            ? (fileStore.currentSource?.id ?? "")
            : fileStore.currentSourceId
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
        if lockedFavoritesOnly, !entry.favorite {
            return false
        }
        if keyword.isEmpty { return true }
        return entry.title.lowercased().contains(keyword)
            || sourceName(entry.source).lowercased().contains(keyword)
    }

    /// 清空当前源收藏（2.3.1）：只取消收藏标记，不删
    /// 记录——站源逐条调 setFavorite，文件逐条调
    /// fileStore.setFavorite；绝不能走全清
    private func clearCurrentFavorites() {
        if sourceKind == .station {
            for entry in historyStore.entries
            where entry.source == moduleStore.currentSourceId
                && entry.favorite {
                historyStore.setFavorite(dramaId: entry.dramaId, favorite: false)
            }
        } else {
            guard !currentFileSourceId.isEmpty else { return }
            for record in fileStore.records
            where record.progress.favorite
                && record.progress.sourceId == currentFileSourceId {
                fileStore.setFavorite(key: record.key, favorite: false)
            }
        }
    }

    @ViewBuilder
    private var stationContent: some View {
        VStack(spacing: 12) {
            searchField
            stationGrid
        }
        .onAppear {
            // 历史封面预取（修复轮 15，F4；批次 B 收窄）：
            // 只预取当前源（锁定模式再只取收藏）的封面，
            // 不再把其他源的封面也全量拉一遍
            CoverImageCache.prefetch(
                urls: historyStore.entries.lazy.filter {
                    (moduleStore.currentSourceId.isEmpty
                        || $0.source == moduleStore.currentSourceId)
                        && (!lockedFavoritesOnly || $0.favorite)
                }.compactMap { URL(string: $0.coverURL) }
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
            if lockedFavoritesOnly {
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
    private func resumeStation(_ entry: StationHistoryEntry) {
        guard resumingStationId == nil else { return }
        guard let provider = moduleStore.provider(for: entry.source) else {
            notice = "源模块未安装或已停用，无法续播"
            return
        }
        resumingStationId = entry.dramaId
        Task {
            defer { resumingStationId = nil }
            guard let detail = try? await provider.detail(
                sourceId: entry.resolvedSourceId
            ), !detail.chapters.isEmpty else {
                notice = "详情加载失败，请重试"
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
                notice = "这部剧的详情对不上，已取消续播"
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

    // MARK: - 文件

    /// 当前文件源的播放记录（2.3.1）：只取当前源的，
    /// 锁定模式再只取已收藏的
    private var visibleFileRecords: [FileHistoryRecord] {
        guard !currentFileSourceId.isEmpty else { return [] }
        let keyword = query
            .trimmingCharacters(in: .whitespaces).lowercased()
        return fileStore.records.filter { record in
            let progress = record.progress
            guard progress.sourceId == currentFileSourceId,
                  !lockedFavoritesOnly || progress.favorite
            else { return false }
            if keyword.isEmpty { return true }
            return progress.title.lowercased().contains(keyword)
                || progress.sourceName.lowercased().contains(keyword)
        }
    }

    @ViewBuilder
    private var fileList: some View {
        // 文件侧补搜索（批次 B 完善）：与站源侧同一
        // 搜索框、同一 query，记录多了也能找
        searchField
        if fileStore.currentSource == nil {
            ContentUnavailableView(
                "还没有文件源",
                systemImage: "folder.badge.plus",
                description: Text("去「资源」页添加文件源。")
            )
        } else if visibleFileRecords.isEmpty {
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                ContentUnavailableView(
                    "没有匹配的记录",
                    systemImage: "magnifyingglass",
                    description: Text("换个关键词试试。")
                )
            } else if lockedFavoritesOnly {
                ContentUnavailableView(
                    "这个文件源还没有收藏",
                    systemImage: "star",
                    description: Text("在文件浏览里长按文件收藏，或在历史里左滑收藏。")
                )
            } else {
                ContentUnavailableView(
                    "这个文件源还没有播放记录",
                    systemImage: "clock",
                    description: Text("播过的文件会记在这里，点开就能接着播。")
                )
            }
        } else {
            List {
                ForEach(visibleFileRecords) { record in
                    fileRow(record)
                }
            }
            .listStyle(.plain)
            // 切源回顶（2.3.1）：源一切换即重建列表、回到顶部
            .id("history-file-\(fileStore.currentSourceId)")
        }
    }

    private func fileRow(_ record: FileHistoryRecord) -> some View {
        let progress = record.progress
        return Button {
            Task { await resumeFile(record) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "movieclapper")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(progress.title.isEmpty ? "文件" : progress.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Text([
                        progress.sourceName,
                        progressText(progress.position, progress.duration),
                    ].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if progress.duration > 0 {
                        ProgressView(value: min(1, progress.position / progress.duration))
                            // 修复轮 27：进度条改跟随主题色
                            .tint(appearance.themeColor.seed)
                    }
                }
                Spacer()
                if resumingId == record.key {
                    ProgressView()
                } else {
                    Image(systemName: "play.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button("删除", role: .destructive) {
                fileStore.removeProgress(record.key)
            }
        }
        .swipeActions(edge: .leading) {
            // 收藏开关（2.3.1 记录级收藏）：锁定模式下
            // 取消收藏即该行消失（过滤条件不再满足）
            Button(record.progress.favorite ? "取消收藏" : "收藏") {
                fileStore.setFavorite(
                    key: record.key, favorite: !record.progress.favorite
                )
            }
            .tint(appearance.themeColor.seed)
        }
    }

    private func progressText(_ position: Double, _ duration: Double) -> String {
        if duration > 1, position >= duration - 1 {
            return "已看完"
        }
        if position > 0 {
            return "看到 \(clockText(position))"
        }
        return "未开始"
    }

    private func resumeFile(_ record: FileHistoryRecord) async {
        notice = nil
        let progress = record.progress
        guard let source = fileStore.sourceById(progress.sourceId) else {
            notice = "这个文件源已被删除，无法续播"
            return
        }
        resumingId = record.key
        defer { resumingId = nil }
        let session = PlaybackSession()
        session.displayTitle = progress.title
        session.onRefresh = { [source] _ in
            // 恢复时重新取址（云盘/直链地址可能已过期）
            if source.type == .http {
                guard let url = URL(string: progress.url.isEmpty ? source.url : progress.url)
                else { return nil }
                return PlaybackRequest(url: url, title: progress.title)
            }
            let client = createFileSourceClient(source)
            let entry = FileEntry(
                name: progress.title,
                href: progress.ref.isEmpty ? progress.url : progress.ref,
                isDirectory: false
            )
            guard let target = try? await client.target(entry),
                  let url = URL(string: target.url) else { return nil }
            return PlaybackRequest(url: url, headers: target.headers, title: progress.title)
        }
        session.onProgress = { [fileStore, source] _, position, duration in
            fileStore.saveProgress(
                record.key,
                position: position,
                duration: duration,
                title: progress.title,
                sourceName: source.name,
                sourceId: source.id,
                ref: progress.ref
            )
        }
        do {
            let request: PlaybackRequest
            if source.type == .http {
                guard let url = URL(string: progress.url.isEmpty ? source.url : progress.url) else {
                    notice = "地址无效"
                    return
                }
                request = PlaybackRequest(
                    url: url, title: progress.title,
                    startPosition: progress.finished ? 0 : progress.position
                )
            } else {
                let client = createFileSourceClient(source)
                let entry = FileEntry(
                    name: progress.title,
                    href: progress.ref.isEmpty ? progress.url : progress.ref,
                    isDirectory: false
                )
                let target = try await client.target(entry)
                guard let url = URL(string: target.url) else {
                    notice = "播放地址无效"
                    return
                }
                request = PlaybackRequest(
                    url: url, headers: target.headers, title: progress.title,
                    startPosition: progress.finished ? 0 : progress.position
                )
            }
            playSession = session
            playRequest = request
            // 文件续播地址已备好，不走延迟取址（修复轮 26）
            pendingResumeResolve = nil
            showPlayer = true
        } catch {
            notice = error.localizedDescription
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
    }
}
