import SwiftUI

/// 下载页：任务列表（进度/完成/失败/删除），下完点开本地播放。
/// 任务重试时由 DownloadManager 的取址器重新取址（App 启动
/// 时在 installResolvers 里注入：站源 resolveMedia、文件源
/// 定位符取址、FTP 走 RETR 通道）。
struct DownloadsView: View {
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var appearance: AppearanceStore

    @State private var playRequest: PlaybackRequest?
    @State private var playSession: PlaybackSession?
    @State private var showPlayer = false
    @State private var notice: String?
    @State private var pendingDelete: DownloadJob?
    @State private var tab = 0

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
        return NavigationStack {
            VStack(spacing: 0) {
                Picker("下载分类", selection: $tab) {
                    Text("下载中 \(active.count)").tag(0)
                    Text("已下载 \(completed.count)").tag(1)
                }
                .pickerStyle(.segmented)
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
                        if let notice {
                            Text(notice)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(visible) { job in
                            jobRow(job)
                        }
                    }
                    .listStyle(.plain)
                    // 任务增删补过渡动画（修复轮 15，F3）：
                    // 只以成员 id 为动画值，进度刷新不触发
                    .animation(.easeInOut(duration: 0.2), value: visible.map(\.id))
                }
            }
            .navigationTitle("下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if active.contains(where: { $0.state == "queued" || $0.state == "downloading" }) {
                    Button("全部暂停") { downloads.pauseAll() }
                }
                if active.contains(where: { $0.state == "paused" || $0.state == "failed" }) {
                    Button("全部继续") { downloads.resumeAll() }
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
                    if let target = pendingDelete {
                        downloads.delete(target)
                    }
                    pendingDelete = nil
                }
                Button("取消", role: .cancel) { pendingDelete = nil }
            }
        }
    }

    private func jobRow(_ job: DownloadJob) -> some View {
        HStack(spacing: 12) {
            Image(systemName: job.kind == "station" ? "tv" : "doc")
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
                Button {
                    play(job)
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.title2)
                        // 修复轮 27：改跟随主题色（旧版写死绿）
                        .foregroundStyle(appearance.themeColor.seed)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放 \(job.title)")
            case "downloading", "queued":
                Button {
                    downloads.pause(job)
                } label: {
                    Image(systemName: "pause.circle")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("暂停 \(job.title)")
            case "paused":
                Button {
                    downloads.resume(job)
                } label: {
                    Image(systemName: "play.circle")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("继续下载 \(job.title)")
            case "failed":
                Button {
                    downloads.retry(job)
                } label: {
                    Image(systemName: "arrow.clockwise.circle")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重试下载 \(job.title)")
            default:
                EmptyView()
            }
        }
        .contentShape(Rectangle())
        .swipeActions(edge: .trailing) {
            Button("删除", role: .destructive) { pendingDelete = job }
        }
    }

    private func subtitle(_ job: DownloadJob) -> String {
        var parts = [job.subtitle, job.stateLabel]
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

    private func play(_ job: DownloadJob) {
        // 本地播放会话：失败时可「改为在线播放」，恢复取址也
        // 走在线地址（对齐 Flutter 本地失败的在线回退）
        let session = PlaybackSession()
        session.displayTitle = job.title
        session.onlineFallback = { [downloads] _ in
            await downloads.fallbackRequest(for: job)
        }
        session.onRefresh = { [downloads] _ in
            await downloads.fallbackRequest(for: job)
        }
        if job.fileName == "playlist.m3u8" {
            guard let url = LocalFileServer.shared.url(
                jobId: job.id, fileName: "playlist.m3u8",
                root: downloads.downloadsDirectory
            ) else {
                notice = "本地播放服务启动失败"
                return
            }
            playSession = session
            playRequest = PlaybackRequest(
                url: url, title: "\(job.title) \(job.subtitle)", isLocal: true
            )
            showPlayer = true
            return
        }
        guard let fileURL = downloads.localFileURL(job) else {
            notice = "本地文件不存在，可能已被删除"
            return
        }
        playSession = session
        playRequest = PlaybackRequest(
            url: fileURL, title: "\(job.title) \(job.subtitle)", isLocal: true
        )
        showPlayer = true
    }
}
