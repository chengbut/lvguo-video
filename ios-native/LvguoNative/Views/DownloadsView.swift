import Network
import SwiftUI

/// 下载页：任务列表（进度/完成/失败/删除），下完点开本地播放。
/// 任务重试时由 DownloadManager 的取址器重新取址（App 启动
/// 时在 installResolvers 里注入站源 resolveMedia）。
struct DownloadsView: View {
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var historyStore: HistoryStore
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var appearance: AppearanceStore

    @State private var playRequest: PlaybackRequest?
    @State private var playSession: PlaybackSession?
    @State private var showPlayer = false
    @State private var notice: String?
    /// toast 序号：同文案连点重新呈现/计时
    @State private var noticeSeq = 0
    @State private var pendingDelete: DownloadJob?
    @State private var tab = 0
    /// 已点暂停、等传输真正停下的任务：本地
    /// 立即置「暂停中」，不等取消回调才有反馈
    @State private var pausingIds: Set<String> = []
    /// 当前是否在 Wi-Fi 上（本页自带监听，
    /// DownloadManager 的 pathIsWiFi 是私有的）：
    /// 仅 Wi-Fi 闸门挡住排队任务时给解释
    @State private var pathIsWiFi: Bool?
    @State private var pathMonitor = NWPathMonitor()
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    /// 页签对齐 Flutter downloads_page.dart：「下载中 N」「已下载 N」
    /// （Flutter 另有「合并 N」页签是手动合并已下载 HLS 的入口；
    /// 原生在下载完成时自动合并为单文件，该功能已被吸收，
    /// 不再单设页签，见 README 对齐表）
    private var activeJobs: [DownloadJob] {
        downloads.jobs.filter { $0.state != "completed" }
    }

    private var completedJobs: [DownloadJob] {
        downloads.jobs.filter { $0.state == "completed" }
    }

    var body: some View {
        // 分组只算一次（批次 D 去冗余）：旧版 body
        // 里 active/completed 被反复 filter（页签
        // 计数、列表、工具栏各一遍），进度高频刷新
        // 时整页重算被放大
        let active = activeJobs
        let completed = completedJobs
        let visible = tab == 0 ? active : completed
        return Group {
            VStack(spacing: 0) {
                Picker("下载分类", selection: $tab) {
                    Text("下载中 \(active.count)").tag(0)
                    Text("已下载 \(completed.count)").tag(1)
                }
                .pickerStyle(.segmented)
                .onChange(of: tab) { _, _ in
                    Haptics.selection()
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                if visible.isEmpty {
                    ContentUnavailableView(
                        tab == 0 ? "暂无下载中的任务" : "暂无已下载",
                        systemImage: "arrow.down.circle",
                        description: Text("在详情页点「下载选集」选集数，或在文件浏览页点下载按钮。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(visible) { job in
                            jobRow(job)
                        }
                    }
                    .listStyle(.plain)
                    // 任务增删补过渡动画（修复轮 15，F3）：
                    // 只以成员 id 为动画值，进度刷新不触发
                    .animation(
                        reduceMotion ? nil
                            : .easeInOut(duration: 0.2),
                        value: visible.map(\.id))
                }
            }
            .navigationTitle("下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if active.contains(where: { $0.state == "queued" || $0.state == "downloading" }) {
                    Button("全部暂停") {
                        Haptics.tap()
                        for job in active where job.state == "downloading" {
                            markPausing(job)
                        }
                        downloads.pauseAll()
                    }
                }
                if active.contains(where: { $0.state == "paused" || $0.state == "failed" }) {
                    Button("全部继续") {
                        Haptics.tap()
                        downloads.resumeAll()
                    }
                }
            }
            .fullScreenCover(isPresented: $showPlayer) {
                if let playRequest {
                    PlayerPage(request: playRequest, session: playSession)
                }
            }
            .confirmationDialog(
                "删除下载「\(pendingDelete?.title ?? "")」？",
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    Haptics.tap()
                    if let target = pendingDelete {
                        downloads.delete(target)
                    }
                    pendingDelete = nil
                }
                Button("取消", role: .cancel) { pendingDelete = nil }
            }
            // notice 改底部 toast：旧版是列表顶部
            // 一行，滚下去就看不见且永不清除
            .overlay(alignment: .bottom) {
                if let notice {
                    Text(notice)
                        .font(.footnote)
                        .padding(12)
                        .glassEffect(
                            .regular, in: RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.2),
                value: noticeSeq)
            .task(id: noticeSeq) {
                guard notice != nil else { return }
                let seq = noticeSeq
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled, seq == noticeSeq else { return }
                notice = nil
            }
            .onAppear { startPathMonitor() }
            .onDisappear {
                pathMonitor.pathUpdateHandler = nil
                pathMonitor.cancel()
            }
            // 任务真正停下（或已消失）就清「暂停中」
            .onChange(of: downloads.jobs.map { "\($0.id):\($0.state)" }) { _, _ in
                pausingIds = pausingIds.filter { id in
                    downloads.jobs.first { $0.id == id }?.state
                        == "downloading"
                }
            }
        }
    }

    private func showNotice(_ text: String) {
        noticeSeq += 1
        notice = text
    }

    private func startPathMonitor() {
        // NWPathMonitor cancel 后不能重启，
        // 每次出现新建一个再 start；替换前先断
        // 旧 monitor 的 handler 再 cancel，防旧
        // 回调写回与 handler 保留环累积
        pathMonitor.pathUpdateHandler = nil
        pathMonitor.cancel()
        pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { path in
            let wifi = path.usesInterfaceType(.wifi)
            DispatchQueue.main.async { pathIsWiFi = wifi }
        }
        pathMonitor.start(queue: DispatchQueue(
            label: "lvguo.downloads.path", qos: .utility))
    }

    /// 点暂停立即本地置「暂停中」：downloading
    /// 的取消是异步的，旧版点完毫无变化直到
    /// 传输真停；15 秒兜底清标记防卡死
    private func markPausing(_ job: DownloadJob) {
        guard job.state == "downloading" else { return }
        pausingIds.insert(job.id)
        let id = job.id
        Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            pausingIds.remove(id)
        }
    }

    private func pause(_ job: DownloadJob) {
        markPausing(job)
        downloads.pause(job)
    }

    /// 整行主操作：已下载播放、下载中/排队暂停、
    /// 已暂停继续、失败重试；处理中无操作
    private func primaryAction(_ job: DownloadJob) {
        switch job.state {
        case "completed": play(job)
        case "downloading", "queued":
            if !pausingIds.contains(job.id) { pause(job) }
        case "paused": downloads.resume(job)
        case "failed": downloads.retry(job)
        default: break
        }
    }

    private func jobRow(_ job: DownloadJob) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "tv")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(subtitle(job))
                    .font(.caption)
                    .foregroundStyle(job.state == "failed" ? .red : .secondary)
                    .lineLimit(2)
                if job.state == "downloading" || job.state == "queued"
                    || job.state == "paused" || job.state == "converting" {
                    ProgressView(
                        value: min(max(job.progress, 0), 1)
                    )
                        // 修复轮 27：进度条改跟随主题色
                        .tint(appearance.themeColor.seed)
                }
            }
            Spacer()
            switch job.state {
            case "completed":
                // 行尾只留图标视觉：动作由整行
                // onTap 独占，防 Button 与整行双触发
                Image(systemName: "play.circle.fill")
                    .font(.title2)
                    // 修复轮 27：改跟随主题色（旧版写死绿）
                    .foregroundStyle(appearance.themeColor.seed)
                    // 图标命中补到 44（旧版约 28）
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("播放 \(job.title)")
            case "downloading", "queued":
                if pausingIds.contains(job.id) {
                    // 暂停中即时反馈：转圈代替暂停钮
                    ProgressView()
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("正在暂停 \(job.title)")
                } else {
                    Image(systemName: "pause.circle")
                        .font(.title2)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel("暂停 \(job.title)")
                }
            case "paused":
                Image(systemName: "play.circle")
                    .font(.title2)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("继续下载 \(job.title)")
            case "failed":
                Image(systemName: "arrow.clockwise.circle")
                    .font(.title2)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("重试下载 \(job.title)")
            case "converting":
                // 处理中给转圈+文案：旧版整行无按钮
                // 无反馈，像卡死
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("处理中")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
                .accessibilityLabel("正在处理 \(job.title)")
            default:
                EmptyView()
            }
        }
        .contentShape(Rectangle())
        // 整行可点走主操作且独占点按：行尾图标
        // 只作视觉（各状态动作与 primaryAction
        // 一致），不再与整行双触发
        .onTapGesture {
            Haptics.tap()
            primaryAction(job)
        }
        .swipeActions(edge: .trailing) {
            Button("删除", role: .destructive) {
                Haptics.tap()
                pendingDelete = job
            }
        }
    }

    private func subtitle(_ job: DownloadJob) -> String {
        var label = job.stateLabel
        if pausingIds.contains(job.id), job.state == "downloading" {
            label = "暂停中…"
        } else if job.state == "queued",
                  DownloadPolicy.wifiOnlyDownloads,
                  pathIsWiFi == false {
            // 被仅 Wi-Fi 闸门挡住要说清：旧版只显
            // 「等待下载」，用户以为队列卡死
            label = "等待 Wi-Fi（仅 Wi-Fi 下载已开启）"
        }
        var parts = [job.subtitle, label]
        if job.state == "failed", !job.error.isEmpty {
            parts.append(job.error)
        }
        if !job.note.isEmpty {
            parts.append(job.note)
        }
        if job.state == "downloading" || job.state == "paused" {
            if job.isHLS, job.hlsTotal > 0 {
                parts.append("分片 \(job.hlsDone)/\(job.hlsTotal)")
            } else if job.bytes > 0 {
                parts.append(storageSizeText(job.bytes))
            }
        }
        if job.state == "completed", job.bytes > 0 {
            parts.append(storageSizeText(job.bytes))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 同剧已下载集（181 合并核验选集连播）：
    /// dramaJSON 的 source/sourceId 认同剧，旧任务
    /// 无 dramaJSON 按标题+模块兜底；同集重复下载
    /// 只留一份（点开的那份优先）
    private func siblingJobs(_ job: DownloadJob) -> [DownloadJob] {
        func identity(_ item: DownloadJob) -> String {
            if let data = item.dramaJSON.data(using: .utf8),
               let dict = (try? JSONSerialization.jsonObject(
                   with: data)) as? [String: Any] {
                let source = JSON.dictString(dict["source"])
                    .isEmpty ? item.moduleId
                    : JSON.dictString(dict["source"])
                let sourceId = JSON.dictString(dict["sourceId"])
                if !source.isEmpty, !sourceId.isEmpty {
                    return source + ":" + sourceId
                }
            }
            return item.moduleId + "|" + item.title
        }
        let key = identity(job)
        var byEpisode: [Int: DownloadJob] = [:]
        for item in downloads.jobs
        where item.state == "completed"
            && identity(item) == key {
            if byEpisode[item.episodeIndex] == nil
                || item.id == job.id {
                byEpisode[item.episodeIndex] = item
            }
        }
        let sorted = byEpisode.values.sorted {
            $0.episodeIndex < $1.episodeIndex
        }
        return sorted.isEmpty ? [job] : sorted
    }

    private func play(_ job: DownloadJob) {
        // 本地播放会话（181 合并核验）：同剧已下
        // 载集组选集表，上下集/选集/自动连播在
        // 本地集间切，续播点取同集历史进度；失败
        // 时可「改为在线播放」，恢复取址也走在线
        // 地址（对齐 Flutter 本地失败的在线回退）
        let siblings = siblingJobs(job)
        let startSibling = siblings.firstIndex {
            $0.id == job.id
        } ?? 0
        let session = PlaybackSession()
        session.displayTitle = job.title
        session.index = startSibling
        session.canPrevious = startSibling > 0
        session.canNext = startSibling < siblings.count - 1
        session.episodeLabels = siblings.map {
            $0.subtitle.isEmpty
                ? "\($0.episodeIndex + 1)" : $0.subtitle
        }
        // 下载播放写历史（159）：dramaJSON 有源/id
        // 才记，开始/暂停/退出/切集经 PlayerPage
        // 立即推、播放中 10 秒推；集号跟当前本地
        // 集走（旧版写死点开那集，切集后历史串集）
        var dramaSource = ""
        var dramaSourceId = ""
        var dramaCover = ""
        var dramaPlatform = ""
        if let data = job.dramaJSON.data(using: .utf8),
           let dict = (try? JSONSerialization.jsonObject(
               with: data)) as? [String: Any] {
            dramaSource = JSON.dictString(dict["source"])
                .isEmpty ? job.moduleId
                : JSON.dictString(dict["source"])
            dramaSourceId = JSON.dictString(dict["sourceId"])
            dramaCover = JSON.dictString(dict["cover"])
            dramaPlatform = JSON.dictString(dict["platform"])
        }
        session.coverURL = dramaCover
        if !dramaSource.isEmpty, !dramaSourceId.isEmpty {
            let source = dramaSource
            let sourceId = dramaSourceId
            let cover = dramaCover
            let platform = dramaPlatform
            let makeEntry: (PlaybackSession, Double, Double)
                -> StationHistoryEntry = {
                    session, position, duration in
                let current = siblings.indices
                    .contains(session.index)
                    ? siblings[session.index] : job
                var entry = StationHistoryEntry()
                entry.dramaId = "\(source):\(sourceId)"
                entry.source = source
                entry.sourceId = sourceId
                entry.platform = platform
                entry.title = current.title
                entry.coverURL = cover
                entry.totalEpisodes = current.episodeTotal
                entry.episodeIndex = current.episodeIndex
                entry.episodeLabel =
                    "\(current.episodeIndex + 1)"
                entry.position = sanitizedSeconds(position)
                entry.duration = sanitizedSeconds(duration)
                entry.updatedAt = Date()
                return entry
            }
            session.onProgress = { [historyStore, settings]
                session, position, duration in
                Task { @MainActor in
                    guard settings.recordHistory else { return }
                    historyStore.record(
                        makeEntry(session, position, duration))
                }
            }
            session.onImmediateProgress = {
                [historyStore, settings]
                session, position, duration in
                Task { @MainActor in
                    guard settings.recordHistory else { return }
                    historyStore.record(
                        makeEntry(session, position, duration),
                        immediate: true)
                }
            }
        }
        // 本地集请求组装：playlist 走本地服务、
        // 其余直读文件；文件没了回 nil 给播放页
        // toast，不推进集号
        let localRequest: @MainActor (DownloadJob, Double)
            -> PlaybackRequest? = { [downloads] item, start in
            if item.fileName == "playlist.m3u8" {
                guard let url = LocalFileServer.shared.url(
                    jobId: item.id,
                    fileName: "playlist.m3u8",
                    root: downloads.downloadsDirectory
                ) else { return nil }
                return PlaybackRequest(
                    url: url,
                    title: "\(item.title) \(item.subtitle)",
                    startPosition: start, isLocal: true,
                    sourceId: item.moduleId)
            }
            guard let fileURL = downloads.localFileURL(item)
            else { return nil }
            return PlaybackRequest(
                url: fileURL,
                title: "\(item.title) \(item.subtitle)",
                startPosition: start, isLocal: true,
                sourceId: item.moduleId)
        }
        let switchLocal: @MainActor (PlaybackSession, Int)
            -> PlaybackRequest? = { session, target in
            guard siblings.indices.contains(target) else {
                return nil
            }
            guard let request = localRequest(
                siblings[target], 0)
            else {
                session.lastError =
                    "本地文件不存在，可能已被删除"
                return nil
            }
            session.index = target
            session.canPrevious = target > 0
            session.canNext = target < siblings.count - 1
            return request
        }
        session.onNext = { session in
            await MainActor.run {
                switchLocal(session, session.index + 1)
            }
        }
        session.onPrevious = { session in
            await MainActor.run {
                switchLocal(session, session.index - 1)
            }
        }
        session.onSelectEpisode = { session, index in
            await MainActor.run {
                switchLocal(session, index)
            }
        }
        session.onlineFallback = { [downloads] session in
            let current = siblings.indices
                .contains(session.index)
                ? siblings[session.index] : job
            return await downloads.fallbackRequest(
                for: current)
        }
        session.onRefresh = { [downloads] session in
            let current = siblings.indices
                .contains(session.index)
                ? siblings[session.index] : job
            return await downloads.fallbackRequest(
                for: current)
        }
        // 续播点：同集未看完历史进度（>1 秒才续，
        // 净化非有限值），其余从头
        var startPosition = 0.0
        if !dramaSource.isEmpty, !dramaSourceId.isEmpty,
           let entry = historyStore.entry(
               forDramaId: "\(dramaSource):\(dramaSourceId)"),
           entry.episodeIndex == job.episodeIndex,
           !entry.finished {
            let pos = sanitizedSeconds(entry.position)
            if pos > 1 { startPosition = pos }
        }
        guard let request = localRequest(job, startPosition)
        else {
            showNotice(job.fileName == "playlist.m3u8"
                ? "本地播放服务启动失败"
                : "本地文件不存在，可能已被删除")
            return
        }
        playSession = session
        playRequest = request
        notice = nil
        showPlayer = true
    }
}
