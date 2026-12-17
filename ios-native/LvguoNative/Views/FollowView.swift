import SwiftUI

/// 追剧条目（抖音 1.0.12 followList 契约）：官方收藏
/// 与本机追剧合并结果，宿主只呈现模块字段。
struct FollowDramaItem: Identifiable, Equatable {
    var sourceId = ""
    var title = ""
    var coverURL = ""
    var totalEpisodes = 0
    var latestEpisode = 0
    var episode = 0
    var hasUpdate = false
    var newEpisodeCount = 0
    var updateBadge = ""
    var latestEpisodeText = ""
    var pendingSync = false
    var id: String { sourceId }

    static func parse(_ dict: [String: Any]) -> FollowDramaItem? {
        var item = FollowDramaItem()
        item.sourceId = JSON.dictString(dict["sourceId"])
        if item.sourceId.isEmpty {
            item.sourceId = JSON.dictString(dict["seriesId"])
        }
        guard !item.sourceId.isEmpty else { return nil }
        item.title = JSON.dictString(dict["title"])
        if item.title.isEmpty { item.title = JSON.dictString(dict["name"]) }
        item.coverURL = JSON.nativeText(dict["cover"])
        if item.coverURL.isEmpty {
            item.coverURL = JSON.nativeText(dict["coverUrl"])
        }
        item.totalEpisodes = JSON.dictInt(dict["totalEpisodes"])
        item.latestEpisode = JSON.dictInt(dict["latestEpisode"])
        item.episode = JSON.dictInt(dict["episode"])
        item.hasUpdate = JSON.dictBool(dict["hasUpdate"])
        item.newEpisodeCount = JSON.dictInt(dict["newEpisodeCount"])
        item.updateBadge = JSON.dictString(dict["updateBadge"])
        item.latestEpisodeText = JSON.dictString(dict["latestEpisodeText"])
        item.pendingSync = JSON.dictBool(dict["pendingSync"])
        return item
    }

    func dramaItem(source: String) -> DramaItem {
        DramaItem(
            id: "\(source):\(sourceId)", source: source,
            sourceId: sourceId, title: title, desc: "",
            coverURL: coverURL,
            totalEpisodes: max(totalEpisodes, latestEpisode)
        )
    }
}

/// 追剧新集角标共享态：底栏与追剧页共用，模块
/// followList 的 updateCount 为准。
final class FollowBadgeStore: ObservableObject {
    static let shared = FollowBadgeStore()
    @Published var updateCount = 0
    private init() {}
}

/// 追剧页：当前源声明 follow 能力时替代收藏页签。
/// 进页 followList（模块 30 分钟节流），下拉 force
/// 拉云端补推；点条目进详情并 followSeen 清角标。
struct FollowView: View {
    @EnvironmentObject private var moduleStore: ModuleStore
    @EnvironmentObject private var appearance: AppearanceStore
    @State private var items: [FollowDramaItem] = []
    @State private var loading = true
    @State private var notice: String?
    /// toast 序号：同文案连点重新呈现/计时
    @State private var noticeSeq = 0
    /// 加载失败明确态：空态据此给重试入口，
    /// 与「真的暂无追剧」分开
    @State private var loadFailed = false
    /// load 代次：切源/连拉时旧结果不许覆盖
    @State private var loadGeneration = 0
    /// 正在取消追剧的条目（busy 态防连点）
    @State private var unfollowingIds: Set<String> = []
    /// 本页已 markSeen 的条目（源 id|条目 id）：
    /// 列表刷新把 hasUpdate 带回来时重进详情
    /// 不重复 followSeen、不重复扣角标
    @State private var seenUpdateIds: Set<String> = []

    private var provider: ModuleProvider? {
        moduleStore.currentProvider()
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading && items.isEmpty {
                    ProgressView("加载追剧…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if items.isEmpty {
                    // 空态也要能下拉/重试：旧版空态无
                    // refreshable，失败提示却说下拉重试
                    ScrollView {
                        VStack(spacing: 14) {
                            if provider?.supportsFollow != true {
                                ContentUnavailableView(
                                    "当前源不支持追剧",
                                    systemImage: "heart.slash",
                                    description: Text(
                                        "切到支持追剧的源后，追的剧会出现在这里。")
                                )
                            } else if loadFailed {
                                ContentUnavailableView(
                                    "追剧加载失败",
                                    systemImage: "exclamationmark.triangle",
                                    description: Text("下拉重试，或点下方按钮。")
                                )
                            } else {
                                ContentUnavailableView(
                                    "暂无追剧", systemImage: "heart",
                                    description: Text(
                                        "在详情页点「追剧」，有新集会在这里提醒。")
                                )
                            }
                            if provider?.supportsFollow == true {
                                Button {
                                    Task { await load(force: true) }
                                } label: {
                                    Text("重试")
                                        .font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 20)
                                        .frame(minHeight: 44)
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .glassEffect(.regular, in: Capsule())
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                    }
                    .refreshable { await load(force: true) }
                } else {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 100, maximum: 160), spacing: 12)],
                            spacing: 14
                        ) {
                            ForEach(items) { item in
                                NavigationLink {
                                    destination(item)
                                } label: {
                                    cell(item)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(
                                        unfollowingIds.contains(item.id)
                                            ? "取消追剧中…" : "取消追剧",
                                        role: .destructive
                                    ) {
                                        unfollow(item)
                                    }
                                    .disabled(
                                        unfollowingIds.contains(item.id))
                                }
                            }
                        }
                        .padding()
                    }
                    .refreshable { await load(force: true) }
                }
            }
            .navigationTitle("追剧")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await load(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("检查更新")
                    .disabled(provider?.supportsFollow != true)
                }
            }
            .overlay(alignment: .bottom) {
                if let notice {
                    Text(notice).font(.footnote).padding(10)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.bottom, 12)
                        // 不挡触摸 + 定时清除：旧版常驻
                        // 底部拦住网格最后一行点按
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
            .task(id: moduleStore.currentSourceId) {
                await load(force: false)
            }
        }
    }

    private func cell(_ item: FollowDramaItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                CoverFrame(coverURL: item.coverURL, cornerRadius: 10)
                if item.totalEpisodes > 0 || item.latestEpisode > 0 {
                    Text("\(max(item.latestEpisode, item.totalEpisodes))集")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(6)
                        .frame(maxWidth: .infinity,
                               alignment: .topLeading)
                }
                    .coverBlur(source: moduleStore.currentSourceId, explore: false)
                if item.hasUpdate {
                    Text(item.updateBadge.isEmpty
                        ? "更新\(item.newEpisodeCount)集" : item.updateBadge)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.red, in: Capsule())
                        .padding(6)
                }
            }
            Text(item.title).font(.subheadline.weight(.medium))
                .lineLimit(2)
            Text(caption(item)).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1)
        }
        // 整格可点：标题短时右侧空白旧版点不中
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topLeading)
        .contentShape(Rectangle())
        .overlay {
            if unfollowingIds.contains(item.id) {
                ProgressView()
                    .padding(14)
                    .glassEffect(.regular, in: Circle())
            }
        }
    }

    private func caption(_ item: FollowDramaItem) -> String {
        var parts: [String] = []
        if !item.latestEpisodeText.isEmpty {
            parts.append(item.latestEpisodeText)
        } else if item.latestEpisode > 0 {
            parts.append("更新至第\(item.latestEpisode)集")
        }
        if item.episode > 0 { parts.append("看到第\(item.episode)集") }
        if item.pendingSync { parts.append("待同步") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func destination(_ item: FollowDramaItem) -> some View {
        if let provider {
            DramaDetailView(
                provider: provider,
                item: item.dramaItem(source: provider.manifest.id)
            )
            .task { await markSeen(item) }
        } else {
            ContentUnavailableView("源不可用", systemImage: "puzzlepiece.extension")
        }
    }

    private func showNotice(_ text: String) {
        noticeSeq += 1
        notice = text
    }

    private func load(force: Bool) async {
        // 代次守门：切源后旧源结果回来不许覆盖
        // 新源列表，连拉时后发为准
        loadGeneration += 1
        let generation = loadGeneration
        let sourceId = moduleStore.currentSourceId
        guard let provider, provider.supportsFollow else {
            // 不支持追剧清掉上一源残留列表，
            // 空态明确文案才露得出来
            items = []
            loading = false
            loadFailed = false
            return
        }
        let result = await provider.followList(force: force)
        guard generation == loadGeneration,
              moduleStore.currentSourceId == sourceId else { return }
        if let result {
            items = result.items
            FollowBadgeStore.shared.updateCount = result.updateCount
            notice = nil
            loadFailed = false
        } else {
            loadFailed = true
            if items.isEmpty {
                showNotice("追剧加载失败，下拉重试")
            }
        }
        loading = false
    }

    private func markSeen(_ item: FollowDramaItem) async {
        let seenKey = "\(moduleStore.currentSourceId)|\(item.id)"
        guard item.hasUpdate, let provider,
              !seenUpdateIds.contains(seenKey) else { return }
        // await 前先本地标记：并发/重进同一条目
        // 只扣一次角标
        seenUpdateIds.insert(seenKey)
        await provider.followSeen(sourceId: item.sourceId)
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index].hasUpdate = false
            items[index].newEpisodeCount = 0
            items[index].updateBadge = ""
        }
        FollowBadgeStore.shared.updateCount = max(
            0, FollowBadgeStore.shared.updateCount - 1
        )
    }

    private func unfollow(_ item: FollowDramaItem) {
        guard let provider,
              !unfollowingIds.contains(item.id) else { return }
        Haptics.selection()
        // busy 态：格上转圈 + 菜单禁用，防连点
        // 重复发取消请求
        unfollowingIds.insert(item.id)
        Task {
            defer { unfollowingIds.remove(item.id) }
            let drama = item.dramaItem(source: provider.manifest.id)
            if await provider.setFollow(drama: drama, followed: false) != nil {
                items.removeAll { $0.id == item.id }
                if item.hasUpdate {
                    FollowBadgeStore.shared.updateCount = max(
                        0, FollowBadgeStore.shared.updateCount - 1
                    )
                }
            } else {
                showNotice("取消追剧失败，请重试")
            }
        }
    }
}
