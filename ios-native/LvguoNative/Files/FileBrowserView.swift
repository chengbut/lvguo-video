import SwiftUI

/// 文件浏览页：数据源是统一的 FileSourceClient（WebDAV / FTP /
/// 天翼·移动原生都走这个接口，页面不感知差异）。文件夹点一下
/// 进一层，顶部写当前路径；视频文件点击播放，同文件夹的全部
/// 视频组成播放列表供播放页做上/下一（对齐 Flutter
/// FileBrowserPage）。视频行另有下载按钮（文件源文件下载）。
struct FileBrowserView: View {
    let source: FileSource
    var path: String? = nil
    var label: String? = nil

    @EnvironmentObject private var fileStore: FileSourceStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: SettingsStore
    @State private var entries: [FileEntry]?
    @State private var errorText: String?
    @State private var loading = true
    @State private var notice: String?
    @State private var playRequest: PlaybackRequest?
    @State private var playSession: PlaybackSession?
    @State private var showPlayer = false
    /// 点播取链进行中（修复轮 16）：防重复点按并发取链，
    /// 并给等待期一个明确的界面反馈（见 play）
    @State private var opening = false

    private var client: FileSourceClient { createFileSourceClient(source) }

    private var pathLabel: String {
        if let label, !label.isEmpty { return label }
        guard let path else { return "/" }
        return path.removingPercentEncoding ?? path
    }

    var body: some View {
        Group {
            if loading {
                // 加载态带文案（修复轮 16）：旧版只有一只
                // 转圈浮在默认浅色背景上、无任何说明，真机
                // 观感就是「白屏」；加载本身另有 30 秒总
                // 超时守门（见 load），不会无限停在这里
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在打开「\(source.name)」")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorText {
                ContentUnavailableView {
                    Label("无法打开这个文件源", systemImage: "cloud.slash")
                } description: {
                    Text(errorText)
                } actions: {
                    Button("重试") { Task { await load() } }
                }
            } else if let entries, entries.isEmpty {
                ContentUnavailableView(
                    "这个文件夹是空的",
                    systemImage: "folder",
                    description: Text("没有可显示的文件夹或文件。")
                )
            } else if let entries {
                List {
                    if source.type == .mobile, source.nativeMode {
                        // 免流友好提示（修复轮 28）：移动云盘
                        // 取址走官方接口、播放是官方 CDN 预签
                        // 直链（无头），计费按地址识别时有
                        // 机会计入定向免流——只提示，不承诺
                        Text("蜂窝网络播放移动云盘视频，可能计入中国移动云盘定向免流，以中国移动实际计费为准。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(entries) { entry in
                        row(entry)
                    }
                }
                .listStyle(.plain)
                .refreshable { await load() }
            } else {
                // 兜底分支（修复轮 16）：entries 与
                // errorText 都为空又不在加载中时，旧版
                // Group 渲染为空——整页空白无任何出口。
                // 明确落到可重试的错误态，绝不留空白页
                ContentUnavailableView {
                    Label("没能打开这个文件夹", systemImage: "folder.badge.questionmark")
                } description: {
                    Text("列表没有加载出来，可能是网络或登录状态问题。")
                } actions: {
                    Button("重试") { Task { await load() } }
                }
            }
        }
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 10) {
                    Text(pathLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    // 刮削当前文件夹（修复轮 29）：点即
                    // 入队后台刮，不再弹执行页守着看
                    Button {
                        startScrape(
                            ref: path,
                            name: path == nil
                                ? source.name : pathLabel
                        )
                    } label: {
                        Image(systemName: "wand.and.stars")
                    }
                }
            }
        }
        .task { await load() }
        .fullScreenCover(isPresented: $showPlayer) {
            if let playRequest {
                PlayerPage(request: playRequest, session: playSession)
            } else {
                // 兜底（修复轮 16）：地址没准备好却打开了
                // 播放盖时给明确错误与关闭出口，不留空白盖
                ContentUnavailableView {
                    Label("没能打开播放", systemImage: "play.slash")
                } description: {
                    Text("播放地址没有准备好，请关闭后在列表里重试。")
                } actions: {
                    Button("关闭") { showPlayer = false }
                }
            }
        }
    }

    /// 点即开刮（修复轮 29）：入队后台执行，本页只
    /// 给一句反馈；刮削进度与结果在首页片库顶部看
    private func startScrape(ref: String?, name: String) {
        if library.enqueueScrape(
            source: source, folderRef: ref,
            folderName: name, tmdbKeys: settings.effectiveTmdbKeys
        ) {
            notice = "已开始后台刮削「\(name)」，完成后自动进片库"
        } else {
            notice = "「\(name)」已在刮削队列中"
        }
    }

    @ViewBuilder
    private func row(_ entry: FileEntry) -> some View {
        if entry.isDirectory {
            NavigationLink {
                FileBrowserView(
                    source: source,
                    path: entry.href,
                    label: source.nativeMode ? entry.name : nil
                )
            } label: {
                entryLabel(entry, progress: nil)
            }
            // 刮削入口（修复轮 29）：长按文件夹选「刮削
            // 此文件夹」，点即入队后台刮，进度在首页
            // 片库顶部看
            .contextMenu {
                Button {
                    startScrape(ref: entry.href, name: entry.name)
                } label: {
                    Label("刮削此文件夹", systemImage: "wand.and.stars")
                }
            }
        } else {
            HStack {
                Button {
                    if entry.isVideo {
                        Task { await play(entry) }
                    } else {
                        notice = "暂不支持播放这个文件类型"
                    }
                } label: {
                    entryLabel(
                        entry,
                        progress: entry.isVideo
                            ? fileStore.progressFor(client.progressKey(entry)) : nil
                    )
                }
                .buttonStyle(.plain)
                if entry.isVideo {
                    Button {
                        Task { await enqueueDownload(entry) }
                    } label: {
                        Image(systemName: "arrow.down.circle")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                }
            }
            // 收藏入口（2.3.1 记录级收藏）：长按视频行
            // 收藏/取消收藏；无记录时先写一条零进度记录
            // （副作用是该文件同时进历史显示「未开始」，
            // 与站源 favoriteEntry 建条行为一致）
            .contextMenu {
                if entry.isVideo {
                    Button {
                        toggleFavorite(entry)
                    } label: {
                        Label(
                            isFavorite(entry) ? "取消收藏" : "收藏",
                            systemImage: isFavorite(entry)
                                ? "star.slash" : "star"
                        )
                    }
                }
            }
        }
    }

    /// 该文件的收藏状态（2.3.1）：无记录即未收藏
    private func isFavorite(_ entry: FileEntry) -> Bool {
        fileStore.progressFor(client.progressKey(entry))?.favorite ?? false
    }

    /// 收藏开关（2.3.1）：无记录时先写一条零进度
    /// 记录再置标记；取消时只改标记、不删记录
    private func toggleFavorite(_ entry: FileEntry) {
        let key = client.progressKey(entry)
        if fileStore.progressFor(key) == nil {
            fileStore.saveProgress(
                key,
                position: 0, duration: 0,
                title: entry.name,
                sourceName: source.name, sourceId: source.id,
                ref: entry.href
            )
        }
        fileStore.setFavorite(key: key, favorite: !isFavorite(entry))
    }

    private func entryLabel(_ entry: FileEntry, progress: FileProgress?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: entry.isDirectory
                ? "folder.fill"
                : (entry.isVideo ? "movieclapper" : "doc"))
                // 修复轮 27：文件夹图标改跟随主题色
                .foregroundStyle(entry.isDirectory
                    ? appearance.themeColor.seed : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.body)
                    .lineLimit(1)
                Text(subtitle(entry, progress: progress))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: entry.isDirectory ? "chevron.right" : "play.circle")
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private func subtitle(_ entry: FileEntry, progress: FileProgress?) -> String {
        if entry.isDirectory { return "文件夹" }
        if entry.isVideo {
            var parts: [String] = []
            if entry.size > 0 { parts.append(storageSizeText(entry.size)) }
            if let progress, !progress.finished, progress.position > 0 {
                parts.append("看到 \(clockText(progress.position))")
            }
            return parts.isEmpty ? "视频" : parts.joined(separator: " · ")
        }
        return "文件"
    }

    // MARK: - 数据与播放

    private func load() async {
        loading = true
        errorText = nil
        defer { loading = false }
        // 30 秒总超时（修复轮 16）：单请求虽有 25 秒级
        // 超时，但移动云盘列目录是「路由查询 + 分页多
        // 请求」串行，整体没有上限——慢响应时页面无限
        // 停在加载态（真机观感白屏）。到点取消列表任务，
        // 落到带原因的错误态（可重试），不再无限等
        let listTask = Task { try await client.list(path) }
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            listTask.cancel()
        }
        defer { timeoutTask.cancel() }
        do {
            entries = try await listTask.value
        } catch is CancellationError {
            errorText = "加载超时：30 秒没拿到文件列表，请检查网络，或重新登录这个文件源后再试"
        } catch {
            errorText = error.localizedDescription
        }
    }

    /// 组装文件播放会话：同文件夹全部视频为列表，进度按
    /// progressKey 写 FileSourceStore（对齐 Flutter FilePlayerPage
    /// 的记录方式：标题/来源名/来源ID/最近地址/定位符）
    private func makeSession(videos: [FileEntry], startIndex: Int) -> PlaybackSession {
        let session = PlaybackSession()
        let client = self.client
        session.index = startIndex
        session.canPrevious = startIndex > 0
        session.canNext = startIndex < videos.count - 1
        session.displayTitle = videos.indices.contains(startIndex)
            ? videos[startIndex].name : source.name
        session.episodeLabels = videos.map(\.name)
        session.onProgress = { [fileStore, source] session, position, duration in
            guard videos.indices.contains(session.index) else { return }
            let entry = videos[session.index]
            fileStore.saveProgress(
                client.progressKey(entry),
                position: position,
                duration: duration,
                title: entry.name,
                sourceName: source.name,
                sourceId: source.id,
                ref: entry.href
            )
        }
        func request(for index: Int) async -> PlaybackRequest? {
            guard videos.indices.contains(index) else { return nil }
            let entry = videos[index]
            do {
                let target = try await client.target(entry)
                fileStore.saveProgress(
                    client.progressKey(entry),
                    position: fileStore.progressFor(client.progressKey(entry))?.position ?? 0,
                    duration: fileStore.progressFor(client.progressKey(entry))?.duration ?? 0,
                    title: entry.name,
                    sourceName: source.name,
                    sourceId: source.id,
                    url: target.url,
                    ref: entry.href
                )
                guard let url = URL(string: target.url) else { return nil }
                return PlaybackRequest(url: url, headers: target.headers, title: entry.name, sourceId: source.id)
            } catch {
                return nil
            }
        }
        session.onNext = { session in
            let next = session.index + 1
            guard videos.indices.contains(next) else { return nil }
            session.index = next
            session.canPrevious = true
            session.canNext = next < videos.count - 1
            session.displayTitle = videos[next].name
            return await request(for: next)
        }
        session.onPrevious = { session in
            let previous = session.index - 1
            guard videos.indices.contains(previous) else { return nil }
            session.index = previous
            session.canPrevious = previous > 0
            session.canNext = true
            session.displayTitle = videos[previous].name
            return await request(for: previous)
        }
        session.onSelectEpisode = { session, index in
            guard videos.indices.contains(index) else { return nil }
            session.index = index
            session.canPrevious = index > 0
            session.canNext = index < videos.count - 1
            session.displayTitle = videos[index].name
            return await request(for: index)
        }
        session.onRefresh = { session in
            await request(for: session.index)
        }
        return session
    }

    private func play(_ entry: FileEntry) async {
        // 取链等待期反馈（修复轮 16）：移动云盘点播是
        // 「路由查询 + 现取下载地址」两次串行请求，旧版
        // 等待期界面毫无变化、失败只在列表顶留一行小字，
        // 用户连点数下也无从知道发生了什么。现点按即在
        // 列表顶给出「正在打开」行，取链中禁重复点按；
        // 失败文案与日记都带上具体原因
        guard !opening else { return }
        opening = true
        notice = "正在打开《\(entry.name)》，现取播放地址…"
        defer { opening = false }
        let videos = (entries ?? []).filter { $0.isVideo }
        let index = videos.firstIndex(of: entry) ?? 0
        do {
            let target = try await client.target(entry)
            guard let url = URL(string: target.url) else {
                // 地址原文是带签名的下载链，不把整条
                // 地址摆到界面上；成因记日记供下轮定位
                DiaryStore.shared.add(
                    "云盘点播取到的地址不是合法 URL（\(source.type.label)，长度 \(target.url.count)）"
                )
                notice = "播放地址无效，请重试或重新登录这个文件源"
                return
            }
            var start: Double = 0
            if let progress = fileStore.progressFor(client.progressKey(entry)),
               !progress.finished {
                start = progress.position
            }
            playSession = makeSession(videos: videos, startIndex: index)
            playRequest = PlaybackRequest(
                url: url, headers: target.headers,
                title: entry.name, startPosition: start,
                sourceId: source.id
            )
            notice = nil
            showPlayer = true
        } catch {
            DiaryStore.shared.add(
                "云盘点播取链失败（\(source.type.label)）：\(error.localizedDescription)"
            )
            notice = "打开失败：\(error.localizedDescription)"
        }
    }

    private func enqueueDownload(_ entry: FileEntry) async {
        do {
            _ = try await downloads.enqueueFile(source: source, entry: entry)
            notice = "已加入下载：\(entry.name)（在「下载」页看进度）"
        } catch {
            notice = error.localizedDescription
        }
    }
}

/// 文件大小标签已收敛（修复轮 32）：原 sizeLabel 与
/// 设置页 storageSizeText 是同一概念的两份实现且口
/// 径不一致（取整位数不同），统一用 storageSizeText

/// 打开一个文件源：HTTP 拉取直接播那条直链；其余进文件浏览页
/// （对齐 Flutter openFileSource）
struct FileSourceOpenView: View {
    let source: FileSource

    @EnvironmentObject private var fileStore: FileSourceStore
    @State private var playRequest: PlaybackRequest?
    @State private var playSession: PlaybackSession?
    @State private var showPlayer = false
    @State private var errorText: String?

    var body: some View {
        if source.type == .http {
            VStack(spacing: 16) {
                Image(systemName: "link")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text(source.name)
                    .font(.headline)
                Text(source.url)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if let errorText {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                Button {
                    playHttp()
                } label: {
                    Label("播放", systemImage: "play.fill")
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.glass)
            }
            .padding()
            .navigationTitle(source.name)
            .navigationBarTitleDisplayMode(.inline)
            .fullScreenCover(isPresented: $showPlayer) {
                if let playRequest {
                    PlayerPage(request: playRequest, session: playSession)
                } else {
                    // 兜底（修复轮 16，同浏览页）：不留空白盖
                    ContentUnavailableView {
                        Label("没能打开播放", systemImage: "play.slash")
                    } description: {
                        Text("播放地址没有准备好，请关闭后重试。")
                    } actions: {
                        Button("关闭") { showPlayer = false }
                    }
                }
            }
        } else {
            FileBrowserView(source: source)
        }
    }

    private func playHttp() {
        guard let url = URL(string: source.url) else {
            errorText = "地址无效"
            return
        }
        let session = PlaybackSession()
        session.displayTitle = source.name
        session.onRefresh = { [source] _ in
            guard let url = URL(string: source.url) else { return nil }
            return PlaybackRequest(url: url, title: source.name, sourceId: source.id)
        }
        session.onProgress = { [fileStore, source] _, position, duration in
            fileStore.saveProgress(
                source.url,
                position: position,
                duration: duration,
                title: source.name,
                sourceName: source.name,
                sourceId: source.id,
                url: source.url,
                ref: ""
            )
        }
        var start: Double = 0
        if let progress = fileStore.progressFor(source.url), !progress.finished {
            start = progress.position
        }
        playSession = session
        playRequest = PlaybackRequest(
            url: url, title: source.name, startPosition: start,
            sourceId: source.id
        )
        showPlayer = true
    }
}
