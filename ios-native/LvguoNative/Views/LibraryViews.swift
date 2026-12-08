import SwiftUI

/// 片库界面组（修复轮 27）：首页文件源页的海报墙
/// （当前源的刮削成果）、剧目详情（集列表 + 播放）、
/// 手动改绑页、片库设置（TMDB Key）。刮削自修复
/// 轮 29 起改走 LibraryStore 后台队列（点即开刮、
/// 进度在片库区头部），不再有刮削执行页。
/// 数据 = LibraryStore（ScrapeLibrary.swift），与资
/// 源页「设为当前 + 选夹刮削」联动同一份数据。

/// 元数据源标识 → 展示名（片库详情与改绑列表共用）
func metaSourceLabel(_ source: String) -> String {
    switch source {
    case "tmdb": return "TMDB"
    case "bangumi": return "Bangumi"
    case "douban": return "豆瓣"
    case "maoyan": return "猫眼"
    case "bilibili": return "Bilibili"
    default: return ""
    }
}

// MARK: - 首页片库区

/// 首页文件模式顶部的片库区：当前源已刮削的剧目
/// 海报墙（爆米花式固定封面）；点头部「浏览文件」
/// 回到文件夹浏览
struct LibrarySectionView: View {
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var library: LibraryStore
    let source: FileSource
    let shows: [ScrapedShow]
    @State private var showSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("片库")
                    .font(.headline)
                Text(source.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("片库设置")
                NavigationLink {
                    FileSourceOpenView(source: source)
                } label: {
                    Text("浏览文件")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(
                            Color.primary.opacity(0.06), in: Capsule()
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            // 后台刮削状态（修复轮 29）：本源正在刮的
            // 显进度行，最近一次结果显一句话——刮削在
            // 后台跑，用户在这里看得到它在动
            if let job = library.activeScrapeJob,
               job.source.id == source.id {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("刮削中：\(job.folderName) · \(job.phase)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    if library.queuedScrapeCount > 0 {
                        Text("另有 \(library.queuedScrapeCount) 个排队")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    // 取消刮削（批次 C 的 cancelAllScrapes）：
                    // 清排队并停正在刮的，已入库保留
                    Button("取消") {
                        library.cancelAllScrapes()
                    }
                    .font(.caption.weight(.medium))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("取消全部刮削")
                }
            } else if let note = library.lastScrapeNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            // 瀑布流（2.3.1）：两列，列间距 12、行间距
            // 14，按下标奇偶一次分列定死——不按载入后
            // 的高度动态重分列，条目不会在左右列跳动。
            // 外层已是首页 ScrollView，不再嵌套滚动容器
            let columns = Self.columns(shows)
            HStack(alignment: .top, spacing: 12) {
                LazyVStack(spacing: 14) {
                    ForEach(columns.left) { show in
                        NavigationLink {
                            LibraryShowView(showId: show.id)
                        } label: {
                            LibraryPosterCell(show: show)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)
                LazyVStack(spacing: 14) {
                    ForEach(columns.right) { show in
                        NavigationLink {
                            LibraryShowView(showId: show.id)
                        } label: {
                            LibraryPosterCell(show: show)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $showSettings) {
            LibrarySettingsView(source: source)
        }
        .onAppear {
            // 进场暖缓存（2.3.1）：封面宽高比从缓存图量，
            // 先预取一遍，未载入的格子少跳动
            CoverImageCache.prefetch(
                urls: shows.compactMap { URL(string: $0.coverURL) }
            )
        }
    }

    /// 瀑布流分列一次定死（批次 B）：一遍分完左右列，
    /// 不再左右各 enumerated+filter+map 扫一遍
    private static func columns(
        _ shows: [ScrapedShow]
    ) -> (left: [ScrapedShow], right: [ScrapedShow]) {
        var left: [ScrapedShow] = []
        var right: [ScrapedShow] = []
        left.reserveCapacity((shows.count + 1) / 2)
        right.reserveCapacity(shows.count / 2)
        for (index, show) in shows.enumerated() {
            if index.isMultiple(of: 2) {
                left.append(show)
            } else {
                right.append(show)
            }
        }
        return (left, right)
    }
}

/// 海报格：可变高度封面 + 剧名 + 集数（未匹配的带标记）
/// 封面走 VariableCoverFrame（2.3.1 瀑布流）：按真实
/// 比例撑高，不再用定死 2:3 的 CoverFrame
private struct LibraryPosterCell: View {
    let show: ScrapedShow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VariableCoverFrame(coverURL: show.coverURL, cornerRadius: 10)
            Text(show.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(.primary)
            Text(show.metaSource.isEmpty
                ? "未匹配 · \(show.episodes.count) 个文件"
                : "共 \(show.episodes.count) 集")
                .font(.caption)
                .foregroundStyle(show.metaSource.isEmpty
                    ? .orange : .secondary)
                .lineLimit(1)
        }
    }
}

// MARK: - 剧目详情

/// 片库剧目页：封面头 + 简介 + 按季集列表，点集
/// 直接播绑定的云盘文件（走文件播放链，进度与文
/// 件浏览共用同一份记录）；菜单可重新匹配（手动
/// 纠错）、重刮此文件夹、从片库移除
struct LibraryShowView: View {
    let showId: String

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var fileStore: FileSourceStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var playRequest: PlaybackRequest?
    @State private var playSession: PlaybackSession?
    @State private var showPlayer = false
    @State private var opening = false
    @State private var notice: String?
    @State private var infoNote: String?
    @State private var showRebind = false

    private var show: ScrapedShow? {
        library.shows.first { $0.id == showId }
    }

    private var source: FileSource? {
        guard let show else { return nil }
        return fileStore.sourceById(show.sourceId)
    }

    // 全部集平铺已并入 episodeList 的一次分组
    // （批次 B 删冗余 flatEpisodes，避免重复计算）

    var body: some View {
        Group {
            if let show {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        header(show)
                        if let notice {
                            Text(notice)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                        if let infoNote {
                            Text(infoNote)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if show.metaSource.isEmpty {
                            Text("这部还没匹配到封面信息（按文件夹名展示）。点右上角菜单「重新匹配」可手动选正确的剧目。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        episodeList(show)
                    }
                    .padding()
                }
            } else {
                ContentUnavailableView(
                    "这部剧已不在片库",
                    systemImage: "rectangle.stack.badge.minus",
                    description: Text("它可能已被移除或重新刮削替换。")
                )
            }
        }
        .navigationTitle(show?.title ?? "片库")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showRebind = true
                    } label: {
                        Label("重新匹配", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Button {
                        if let show, let source {
                            if library.enqueueScrape(
                                source: source,
                                folderRef: show.folderRef.isEmpty
                                    ? nil : show.folderRef,
                                folderName: show.folderName,
                                tmdbKeys: settings.effectiveTmdbKeys,
                                force: true
                            ) {
                                infoNote = "已开始后台重刮「\(show.folderName)」"
                            } else {
                                infoNote = "这个文件夹已在刮削队列中"
                            }
                        }
                    } label: {
                        Label("重刮此文件夹", systemImage: "wand.and.stars")
                    }
                    Button(role: .destructive) {
                        if let show { library.removeShow(id: show.id) }
                        dismiss()
                    } label: {
                        Label("从片库移除", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多操作")
            }
        }
        .sheet(isPresented: $showRebind) {
            if let show {
                RebindShowView(show: show)
            }
        }
        .fullScreenCover(isPresented: $showPlayer) {
            if let playRequest {
                PlayerPage(request: playRequest, session: playSession)
            } else {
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

    private func header(_ show: ScrapedShow) -> some View {
        let metaLine = [
            show.year.isEmpty ? "" : show.year,
            "共 \(show.episodes.count) 集",
            metaSourceLabel(show.metaSource),
        ].filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(.quaternary)
                if show.coverURL.isEmpty {
                    Image(systemName: "play.rectangle.on.rectangle")
                        .foregroundStyle(.secondary)
                } else {
                    CoverImageView(url: URL(string: show.coverURL))
                }
            }
            .frame(width: 100, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 6) {
                Text(show.title)
                    .font(.headline)
                if !show.originalTitle.isEmpty,
                   show.originalTitle != show.title {
                    Text(show.originalTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(metaLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !show.overview.isEmpty {
                    Text(show.overview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(6)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        // 内容层详情头不用液态玻璃（批次 B）：主题色
        // 微染底 + 细描边，爆米花式片库头的观感保留
        .background(
            appearance.themeColor.seed.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 20)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func episodeList(_ show: ScrapedShow) -> some View {
        // 一次算清（批次 B）：seasons 与 episodes(inSeason:)
        // 都是计算属性（Set+排序 / filter+排序），旧版
        // flatEpisodes 里算一遍、渲染每季再各算一遍；
        // 现在按季分组一次，flat 由分组拼出
        let grouped = show.seasons.map { season in
            (season: season, episodes: show.episodes(inSeason: season))
        }
        let flat = grouped.flatMap(\.episodes)
        ForEach(grouped, id: \.season) { group in
            LazyVStack(alignment: .leading, spacing: 8) {
                if grouped.count > 1 {
                    Text("第 \(group.season) 季")
                        .font(.subheadline.weight(.semibold))
                }
                ForEach(group.episodes) { episode in
                    Button {
                        if let index = flat.firstIndex(
                            where: { $0.id == episode.id }
                        ) {
                            Task { await play(show: show, flat: flat, at: index) }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text("\(episode.number)")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(episode.title.isEmpty
                                    ? "第 \(episode.number) 集"
                                    : episode.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Text(episode.fileName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if opening {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "play.circle")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // 打开中禁用全部集行（批次 B 状态一致）：
                    // 旧版 opening 只在 play() 里挡重复点，
                    // 界面上看不出在加载、也还能连点
                    .disabled(opening)
                }
            }
        }
    }

    // MARK: 播放（与文件浏览同链：现取地址 + 进度共用）

    private func makeSession(
        source: FileSource, show: ScrapedShow, flat: [ScrapedEpisode]
    ) -> PlaybackSession {
        let session = PlaybackSession()
        let client = createFileSourceClient(source)
        func entry(_ episode: ScrapedEpisode) -> FileEntry {
            FileEntry(
                name: episode.fileName, href: episode.fileRef,
                isDirectory: false
            )
        }
        func label(_ episode: ScrapedEpisode) -> String {
            episode.title.isEmpty
                ? "第 \(episode.number) 集"
                : "第 \(episode.number) 集 \(episode.title)"
        }
        session.episodeLabels = flat.map(label)
        session.onProgress = { [fileStore, source] session, position, duration in
            guard flat.indices.contains(session.index) else { return }
            let episode = flat[session.index]
            fileStore.saveProgress(
                client.progressKey(entry(episode)),
                position: position,
                duration: duration,
                title: episode.fileName,
                sourceName: source.name,
                sourceId: source.id,
                ref: episode.fileRef
            )
        }
        func request(for index: Int) async -> PlaybackRequest? {
            guard flat.indices.contains(index) else { return nil }
            let episode = flat[index]
            do {
                let target = try await client.target(entry(episode))
                guard let url = URL(string: target.url) else { return nil }
                return PlaybackRequest(
                    url: url, headers: target.headers,
                    title: "\(show.title) \(label(episode))",
                    sourceId: source.id
                )
            } catch {
                return nil
            }
        }
        func applyIndex(_ session: PlaybackSession, _ index: Int) {
            session.index = index
            session.canPrevious = index > 0
            session.canNext = index < flat.count - 1
            session.displayTitle =
                "\(show.title) \(label(flat[index]))"
        }
        session.onNext = { session in
            let next = session.index + 1
            guard flat.indices.contains(next) else { return nil }
            applyIndex(session, next)
            return await request(for: next)
        }
        session.onPrevious = { session in
            let previous = session.index - 1
            guard flat.indices.contains(previous) else { return nil }
            applyIndex(session, previous)
            return await request(for: previous)
        }
        session.onSelectEpisode = { session, index in
            guard flat.indices.contains(index) else { return nil }
            applyIndex(session, index)
            return await request(for: index)
        }
        session.onRefresh = { session in
            await request(for: session.index)
        }
        return session
    }

    private func play(
        show: ScrapedShow, flat: [ScrapedEpisode], at index: Int
    ) async {
        guard !opening else { return }
        guard let source else {
            notice = "这个文件源已被删除，无法播放。"
            return
        }
        opening = true
        defer { opening = false }
        let client = createFileSourceClient(source)
        let episode = flat[index]
        let entry = FileEntry(
            name: episode.fileName, href: episode.fileRef,
            isDirectory: false
        )
        do {
            let target = try await client.target(entry)
            guard let url = URL(string: target.url) else {
                notice = "播放地址无效，请重试或重新登录这个文件源"
                return
            }
            var start: Double = 0
            if let progress = fileStore.progressFor(
                client.progressKey(entry)
            ), !progress.finished {
                start = progress.position
            }
            let session = makeSession(source: source, show: show, flat: flat)
            session.index = index
            session.canPrevious = index > 0
            session.canNext = index < flat.count - 1
            session.displayTitle = "\(show.title) 第 \(episode.number) 集"
            playSession = session
            playRequest = PlaybackRequest(
                url: url, headers: target.headers,
                title: episode.fileName, startPosition: start,
                sourceId: source.id
            )
            notice = nil
            showPlayer = true
        } catch {
            notice = "打开失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 手动改绑

/// 重新匹配页：改搜索词重搜，双源结果合并列出，
/// 点一条即套用（元数据 + 集标题），文件绑定不动
struct RebindShowView: View {
    let show: ScrapedShow

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var query: String
    @State private var candidates: [MetaCandidate] = []
    @State private var searching = false
    @State private var applying = false
    @State private var searched = false

    init(show: ScrapedShow) {
        self.show = show
        _query = State(initialValue: show.queryTitle)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    TextField("输入正确的剧名搜索", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("搜索") { Task { await search() } }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .disabled(searching || query.isEmpty)
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .frame(minHeight: 44)
                .background(
                    Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 12)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                )
                if settings.effectiveTmdbKeys.isEmpty {
                    Text("未填 TMDB Key，当前走豆瓣/猫眼/Bangumi/Bilibili 匹配；填 Key 后 TMDB 优先。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if searching || applying {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
                if searched, candidates.isEmpty, !searching {
                    Text("没有搜到结果，换个剧名试试（用中文名或原名）。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                List(candidates) { candidate in
                    Button {
                        Task { await apply(candidate) }
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(.quaternary)
                                if !candidate.coverURL.isEmpty {
                                    CoverImageView(
                                        url: URL(string: candidate.coverURL)
                                    )
                                }
                            }
                            .frame(width: 40, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(candidate.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text([
                                    candidate.year,
                                    candidate.kind == "movie" ? "电影" : "剧集",
                                    metaSourceLabel(candidate.source),
                                    candidate.originalTitle,
                                ].filter { !$0.isEmpty }
                                    .joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(applying)
                }
                .listStyle(.plain)
            }
            .padding()
            .navigationTitle("重新匹配")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") { dismiss() }
                }
            }
            .task { await search() }
        }
    }

    private func search() async {
        guard !query.isEmpty else { return }
        searching = true
        defer { searching = false }
        let result = await MetadataService.searchAll(
            title: query, tmdbKeys: settings.effectiveTmdbKeys
        )
        candidates = result.candidates
        searched = true
    }

    private func apply(_ candidate: MetaCandidate) async {
        applying = true
        defer { applying = false }
        var updated = show
        let titles = await MetadataService.episodeTitles(
            candidate: candidate, seasons: show.seasons,
            tmdbKeys: settings.effectiveTmdbKeys
        )
        ScrapeEngine.apply(candidate: candidate, titles: titles, to: &updated)
        updated.updatedAt = Date()
        library.upsert(updated)
        dismiss()
    }
}

// MARK: - 片库设置

/// 片库设置：TMDB API Key（双源里的主源靠它）+
/// 申请说明；Bangumi 免 Key 无需设置
struct LibrarySettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var keyText: String = ""
    let source: FileSource

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if settings.tmdbApiKeys.isEmpty {
                        Text("还没加 Key。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(settings.tmdbApiKeys, id: \.self) { key in
                        HStack {
                            Text(maskedKey(key))
                            Spacer()
                            Button {
                                settings.tmdbApiKeys.removeAll { $0 == key }
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.red)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除这个 Key")
                        }
                    }
                    HStack(spacing: 8) {
                        SecureField("粘贴 TMDB API Key（v3）", text: $keyText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("添加") { addKey() }
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                            .disabled(
                                keyText.trimmingCharacters(
                                    in: .whitespaces
                                ).isEmpty
                            )
                    }
                } header: {
                    Text("TMDB API Key（自加，可多个）")
                } footer: {
                    Text("在 themoviedb.org 注册后到「设置 → API」免费申请（v3 版 Key）。自加的 Key 按顺序尝试、只存在这台设备上；不填则只走 Bangumi 等其余源。列表只显示后 4 位。")
                }
                Section {
                    let folders = library.watchedFolders(forSource: source.id)
                    if folders.isEmpty {
                        Text("还没加文件夹。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(folders, id: \.self) { folder in
                        HStack {
                            Image(systemName: "folder")
                                .foregroundStyle(.secondary)
                            Text(folder["folderName"] ?? "")
                                .lineLimit(1)
                            Spacer()
                            Button {
                                library.removeWatched(
                                    sourceId: source.id,
                                    folderRef: folder["folderRef"] ?? ""
                                )
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.red)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("移出这个文件夹")
                        }
                    }
                    NavigationLink {
                        FileSourceOpenView(source: source)
                    } label: {
                        Label("添加文件夹", systemImage: "folder.badge.plus")
                    }
                } header: {
                    Text("可刮削的文件夹")
                } footer: {
                    Text("只刮这里列出的文件夹。移出后不再自动回查新文件，已入库的剧目不受影响。添加后在文件夹里长按选「刮削此文件夹」。")
                }
                Section {
                    Text("Bangumi（动漫补源）免 Key、免设置，刮削时自动使用。TMDB 连接不通时也会自动转 Bangumi，不会卡住。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Bangumi")
                }
            }
            .navigationTitle("片库设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 只留「完成」（批次 B 删冗余）：旧版
                // 「取消」与「完成」同为 dismiss 且改动
                // 即时生效，两个按钮语义重复易误解
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    /// Key 掩码（2.3.2）：只显示后 4 位，短 Key 只显示掩码
    private func maskedKey(_ key: String) -> String {
        key.count > 4 ? "••••" + key.suffix(4) : "••••"
    }

    /// 添加 Key（2.3.2）：去空去重，即加即存
    private func addKey() {
        let key = keyText.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return }
        if !settings.tmdbApiKeys.contains(key) {
            settings.tmdbApiKeys.append(key)
        }
        keyText = ""
    }
}
