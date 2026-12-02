import SwiftUI

/// 片库界面组（修复轮 27）：首页文件源页的海报墙
/// （当前源的刮削成果）、剧目详情（集列表 + 播放）、
/// 刮削执行页、手动改绑页、片库设置（TMDB Key）。
/// 数据 = LibraryStore（ScrapeLibrary.swift），与资
/// 源页「设为当前 + 选夹刮削」联动同一份数据。

// MARK: - 首页片库区

/// 首页文件模式顶部的片库区：当前源已刮削的剧目
/// 海报墙（爆米花式固定封面）；点头部「浏览文件」
/// 回到文件夹浏览
struct LibrarySectionView: View {
    @EnvironmentObject private var appearance: AppearanceStore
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
                }
                .buttonStyle(.plain)
                NavigationLink {
                    FileSourceOpenView(source: source)
                } label: {
                    Text("浏览文件")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .glassEffect(.regular, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 104), spacing: 12)],
                spacing: 14
            ) {
                ForEach(shows) { show in
                    NavigationLink {
                        LibraryShowView(showId: show.id)
                    } label: {
                        LibraryPosterCell(show: show)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            LibrarySettingsView()
        }
    }
}

/// 海报格：固定封面 + 剧名 + 集数（未匹配的带标记）
private struct LibraryPosterCell: View {
    let show: ScrapedShow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.quaternary)
                if show.coverURL.isEmpty {
                    Image(systemName: "play.rectangle.on.rectangle")
                        .foregroundStyle(.secondary)
                } else {
                    CoverImageView(url: URL(string: show.coverURL))
                }
            }
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10))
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
    @Environment(\.dismiss) private var dismiss

    @State private var playRequest: PlaybackRequest?
    @State private var playSession: PlaybackSession?
    @State private var showPlayer = false
    @State private var opening = false
    @State private var notice: String?
    @State private var showRebind = false
    @State private var showRescrape = false

    private var show: ScrapedShow? {
        library.shows.first { $0.id == showId }
    }

    private var source: FileSource? {
        guard let show else { return nil }
        return fileStore.sourceById(show.sourceId)
    }

    /// 全部集按季→集号平铺（播放列表顺序）
    private func flatEpisodes(_ show: ScrapedShow) -> [ScrapedEpisode] {
        show.seasons.flatMap { show.episodes(inSeason: $0) }
    }

    var body: some View {
        Group {
            if let show {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header(show)
                        if let notice {
                            Text(notice)
                                .font(.footnote)
                                .foregroundStyle(.red)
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
                        showRescrape = true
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
                }
            }
        }
        .sheet(isPresented: $showRebind) {
            if let show {
                RebindShowView(show: show)
            }
        }
        .sheet(isPresented: $showRescrape) {
            if let show, let source {
                ScrapeFolderView(
                    source: source,
                    folderRef: show.folderRef.isEmpty
                        ? nil : show.folderRef,
                    folderName: show.folderName
                )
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
            show.metaSource == "tmdb" ? "TMDB"
                : (show.metaSource == "bangumi" ? "Bangumi" : ""),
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
        .glassEffect(
            .regular.tint(appearance.themeColor.seed.opacity(0.08)),
            in: RoundedRectangle(cornerRadius: 20)
        )
    }

    @ViewBuilder
    private func episodeList(_ show: ScrapedShow) -> some View {
        let flat = flatEpisodes(show)
        ForEach(show.seasons, id: \.self) { season in
            VStack(alignment: .leading, spacing: 8) {
                if show.seasons.count > 1 {
                    Text("第 \(season) 季")
                        .font(.subheadline.weight(.semibold))
                }
                ForEach(show.episodes(inSeason: season)) { episode in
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
                            Image(systemName: "play.circle")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
                    title: "\(show.title) \(label(episode))"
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
                title: episode.fileName, startPosition: start
            )
            notice = nil
            showPlayer = true
        } catch {
            notice = "打开失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 刮削执行页

/// 刮削执行页：打开即跑，实时显示阶段文案，结束
/// 给结果汇总（识别几部/匹配几部/注意事项）
struct ScrapeFolderView: View {
    let source: FileSource
    let folderRef: String?
    let folderName: String

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var started = false
    @State private var running = false
    @State private var phase = ""
    @State private var outcome: ScrapeOutcome?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if running {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(phase)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                if let outcome {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("共找到 \(outcome.fileCount) 个视频文件，整理成 \(outcome.showCount) 部，匹配到封面信息 \(outcome.matchedCount) 部。")
                            .font(.body)
                        ForEach(outcome.notes, id: \.self) { note in
                            Text(note)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Text("片库在「首页 → 文件源」里看；匹配错的进剧目页用「重新匹配」纠正。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding()
            .navigationTitle("刮削「\(folderName)」")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(running ? "请稍候" : "完成") { dismiss() }
                        .disabled(running)
                }
            }
            .task {
                guard !started else { return }
                started = true
                running = true
                let result = await ScrapeEngine.run(
                    source: source, folderRef: folderRef,
                    folderName: folderName,
                    tmdbKey: settings.tmdbApiKey,
                    library: library,
                    progress: { phase = $0 }
                )
                outcome = result
                running = false
            }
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
                        .disabled(searching || query.isEmpty)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
                if settings.tmdbApiKey.isEmpty {
                    Text("未填 TMDB Key，当前只有 Bangumi 结果；真人剧/电影请先在片库设置里填 Key。")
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
                                    candidate.source == "tmdb"
                                        ? "TMDB" : "Bangumi",
                                    candidate.originalTitle,
                                ].filter { !$0.isEmpty }
                                    .joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
            title: query, tmdbKey: settings.tmdbApiKey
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
            tmdbKey: settings.tmdbApiKey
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
    @Environment(\.dismiss) private var dismiss
    @State private var keyText: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("TMDB API Key", text: $keyText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("TMDB（主信息源）")
                } footer: {
                    Text("在 themoviedb.org 注册后到「设置 → API」免费申请（v3 版 Key）。填了刮削走 TMDB 主匹配 + Bangumi 补动漫；不填只走 Bangumi。Key 只存在这台设备上。")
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        settings.tmdbApiKey =
                            keyText.trimmingCharacters(in: .whitespaces)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear { keyText = settings.tmdbApiKey }
        }
    }
}
