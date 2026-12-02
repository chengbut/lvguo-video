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
struct HistoryView: View {
    @EnvironmentObject private var moduleStore: ModuleStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var historyStore: HistoryStore
    @EnvironmentObject private var fileStore: FileSourceStore
    @EnvironmentObject private var settings: SettingsStore

    @State private var sourceKind: SourceKind = .station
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
    @State private var sourceFilter = ""
    /// 只显示收藏（修复轮 27，用户定）：历史页默认
    /// 只显示收藏，提供开关关掉看全部；开关不持久
    /// 化，每次进历史页都回到默认（只看收藏）
    @State private var favoritesOnly = true

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                GlassSegmentedControl(selection: $sourceKind)
                    .padding(.top, 8)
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
            .navigationTitle("历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if sourceKind == .station {
                            Button("清空站源历史", role: .destructive) {
                                historyStore.clear()
                            }
                        } else {
                            Button("清空文件记录", role: .destructive) {
                                fileStore.clearProgress()
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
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

    private func period(of date: Date) -> Period {
        let calendar = Calendar.current
        let startToday = calendar.startOfDay(for: Date())
        if date >= startToday { return .today }
        if let startYesterday = calendar.date(byAdding: .day, value: -1, to: startToday),
           date >= startYesterday { return .yesterday }
        return .earlier
    }

    /// 筛选来源只列当前实际存在的来源（修复轮 20，
    /// 条目 1）：旧版按历史记录里出现过的源生成 chip，
    /// 模块已卸载的源也照样挂在行里（用户 21:17 定
    /// 「源不存在了就不显示」）。现按已装模块过滤；
    /// 选中的源消失时落到第一个现存源（轮 26 起按
    /// 源分开显示、无「全部来源」，见 selectedSource）
    private var sourceOptions: [String] {
        let installed = Set(moduleStore.modules.map(\.id))
        var seen: [String] = []
        for entry in historyStore.entries
        where !seen.contains(entry.source)
            && installed.contains(entry.source) {
            seen.append(entry.source)
        }
        return seen
    }

    private func sourceName(_ sourceId: String) -> String {
        moduleStore.modules.first { $0.id == sourceId }?.name ?? sourceId
    }

    /// 当前显示的源（修复轮 26，用户定）：历史页按源
    /// 分开显示、不再混排——没有「全部来源」这一档，
    /// 选哪个源只显示哪个源；未选或所选源已消失时
    /// 落到第一个现存源
    private var selectedSource: String {
        if sourceOptions.contains(sourceFilter) {
            return sourceFilter
        }
        return sourceOptions.first ?? ""
    }

    private func matches(_ entry: StationHistoryEntry) -> Bool {
        if !selectedSource.isEmpty, entry.source != selectedSource {
            return false
        }
        // 收藏过滤（修复轮 27）：与按源分开叠加生效
        if favoritesOnly, !entry.favorite {
            return false
        }
        let keyword = query.trimmingCharacters(in: .whitespaces).lowercased()
        if keyword.isEmpty { return true }
        return entry.title.lowercased().contains(keyword)
            || sourceName(entry.source).lowercased().contains(keyword)
    }

    @ViewBuilder
    private var stationContent: some View {
        VStack(spacing: 12) {
            searchField
            favoritesToggle
            if sourceOptions.count > 1 {
                sourceChips
            }
            stationGrid
        }
        // 筛选切换补过渡动画（修复轮 15，F3）
        .animation(.easeInOut(duration: 0.2), value: sourceFilter)
        .animation(.easeInOut(duration: 0.2), value: favoritesOnly)
        // 选中源消失回落（修复轮 20，条目 1；轮 26 改
        // 落点）：当前筛选源被卸载后 sourceOptions 不
        // 再包含它，清掉选择、由 selectedSource 落到
        // 第一个现存源，不留一个筛不出任何东西的死筛选
        .onChange(of: sourceOptions) { _, options in
            if !sourceFilter.isEmpty, !options.contains(sourceFilter) {
                sourceFilter = ""
            }
        }
        .onAppear {
            // 历史封面预取（修复轮 15，F4）
            CoverImageCache.prefetch(
                urls: historyStore.entries.compactMap {
                    URL(string: $0.coverURL)
                }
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
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
    }

    /// 只显示收藏开关行（修复轮 27）：与搜索框同款
    /// 玻璃行，星标 + 文案 + 开关；默认开
    private var favoritesToggle: some View {
        HStack(spacing: 8) {
            Image(systemName: favoritesOnly ? "star.fill" : "star")
                .foregroundStyle(favoritesOnly
                    ? appearance.themeColor.seed : .secondary)
            Text("只显示收藏")
                .font(.subheadline)
            Spacer()
            Toggle("", isOn: $favoritesOnly)
                .labelsHidden()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
    }

    /// 源 chip 的锚定 id（修复轮 20，条目 2）
    private static func sourceChipID(_ source: String) -> String {
        "history-src-\(source)"
    }

    private var sourceChips: some View {
        // 左缘裁切修复（修复轮 20，条目 2）：真机图量得
        // chip 行整体左移 ≈43pt——首 chip 被切掉半字，
        // 而同页搜索框、网格左缘都在 16pt 正常，偏移
        // 只发生在横向 ScrollView 内部（内容初始偏
        // 移）。修法：横向边距改走 contentMargins（滚
        // 动内容口径），并用 ScrollViewReader 在出现
        // 时把首 chip 锚定左缘，初始偏移确定性归零。
        // 轮 26 起没有「全部来源」chip，锚定第一个源
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(sourceOptions, id: \.self) { sourceId in
                        sourceChip(title: sourceName(sourceId), value: sourceId)
                            .id(Self.sourceChipID(sourceId))
                    }
                }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .onAppear {
                if let first = sourceOptions.first {
                    proxy.scrollTo(Self.sourceChipID(first), anchor: .leading)
                }
            }
        }
    }

    private func sourceChip(title: String, value: String) -> some View {
        let selected = selectedSource == value
        return Button {
            sourceFilter = value
        } label: {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .glassEffect(
            selected ? .regular.tint(.white.opacity(0.35)) : .regular,
            in: Capsule()
        )
    }

    @ViewBuilder
    private var stationGrid: some View {
        let visible = historyStore.entries.filter(matches)
        if historyStore.entries.isEmpty {
            ContentUnavailableView(
                "暂无观看记录",
                systemImage: "clock.arrow.circlepath",
                description: Text("从站源看过的剧会出现在这里。")
            )
        } else if visible.isEmpty {
            if favoritesOnly {
                ContentUnavailableView(
                    "暂无收藏",
                    systemImage: "star",
                    description: Text("这个来源还没有收藏的剧。在详情页点星标收藏，或关掉「只显示收藏」看全部历史。")
                )
            } else {
                ContentUnavailableView(
                    "没有匹配的观看记录",
                    systemImage: "magnifyingglass",
                    description: Text("换个关键词或来源试试。")
                )
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Period.allCases, id: \.rawValue) { period in
                        let rows = visible.filter { self.period(of: $0.updatedAt) == period }
                        if !rows.isEmpty {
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
                }
                .padding(.horizontal)
                .padding(.bottom, 16)
            }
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

    @ViewBuilder
    private var fileList: some View {
        if fileStore.records.isEmpty {
            ContentUnavailableView(
                "暂无文件记录",
                systemImage: "clock",
                description: Text("播过的文件会记在这里，点开就能接着播。")
            )
        } else {
            List {
                ForEach(fileStore.records) { record in
                    fileRow(record)
                }
            }
            .listStyle(.plain)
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
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button("删除", role: .destructive) {
                fileStore.removeProgress(record.key)
            }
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
        let episodeNumber = Int(entry.episodeLabel) ?? entry.episodeIndex + 1
        return min(1, Double(episodeNumber) / Double(entry.totalEpisodes))
    }

    private var caption: String {
        let episodeNumber = Int(entry.episodeLabel) ?? entry.episodeIndex + 1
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
                // 同首页格（修复轮 29 补修）：封面框定死
                // 2:3、图片只作 overlay，防横版封面撑宽格子
                RoundedRectangle(cornerRadius: 10)
                    .fill(.quaternary)
                    .overlay {
                        if entry.coverURL.isEmpty {
                            Image(systemName: "play.rectangle.on.rectangle")
                                .foregroundStyle(.secondary)
                        } else {
                            CoverImageView(url: URL(string: entry.coverURL))
                        }
                    }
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
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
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
                                Image(systemName: "play.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 30, height: 30)
                        .background(.black.opacity(0.5), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(5)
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
                // 来源标签改原生玻璃（修复轮 15，G3）：与
                // 首页分类 chip 同口径，不再纯色填充模拟
                .glassEffect(.regular.tint(.white.opacity(0.35)), in: Capsule())
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }
}
