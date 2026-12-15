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
                    ContentUnavailableView(
                        "暂无追剧", systemImage: "heart",
                        description: Text("在详情页点「追剧」，有新集会在这里提醒。")
                    )
                } else {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 104), spacing: 12)],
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
                                    Button("取消追剧", role: .destructive) {
                                        unfollow(item)
                                    }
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
            .overlay(alignment: .bottom) {
                if let notice {
                    Text(notice).font(.footnote).padding(10)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.bottom, 12)
                }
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

    private func load(force: Bool) async {
        guard let provider, provider.supportsFollow else {
            loading = false
            return
        }
        if let result = await provider.followList(force: force) {
            items = result.items
            FollowBadgeStore.shared.updateCount = result.updateCount
            notice = nil
        } else if items.isEmpty {
            notice = "追剧加载失败，下拉重试"
        }
        loading = false
    }

    private func markSeen(_ item: FollowDramaItem) async {
        guard item.hasUpdate, let provider else { return }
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
        guard let provider else { return }
        Haptics.selection()
        Task {
            let drama = item.dramaItem(source: provider.manifest.id)
            if await provider.setFollow(drama: drama, followed: false) != nil {
                items.removeAll { $0.id == item.id }
                if item.hasUpdate {
                    FollowBadgeStore.shared.updateCount = max(
                        0, FollowBadgeStore.shared.updateCount - 1
                    )
                }
            } else {
                notice = "取消追剧失败，请重试"
            }
        }
    }
}
