import SwiftUI

/// 追剧条目（抖音 1.0.12 followList 契约）：官方收藏
/// 与本机追剧合并结果，宿主只呈现模块字段。
/// 追剧不使用源隔离：各源 followList 全量拉取后
/// 同剧（同名）跨源合并成一条显示，主条目优先
/// 当前源，其余源记 alternates（源名胶囊逐个呈现，
/// 取消追剧/清角标对全部源一起生效）。历史与
/// 收藏仍按源隔离，不在此合并。
struct FollowDramaItem: Identifiable, Equatable {
    /// 条目所属源（模块 id）：followList 回来后由
    /// 宿主按拉取的源打标，模块字段本身不带
    var source = ""
    var sourceName = ""
    /// 同剧在其它源的追剧条目（合并显示用）
    var alternates: [FollowDramaItem] = []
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
    /// 跨源合并后 id 必须带源：不同源 sourceId
    /// 可能撞号，只用 sourceId 会让 ForEach 串格
    var id: String { "\(source):\(sourceId)" }

    /// 主条目 + 其它源同剧条目（取消/清角标全量）
    var allEntries: [FollowDramaItem] { [self] + alternates }

    /// 全部源名（胶囊逐个呈现，去重保序）
    var sourceNames: [String] {
        var seen: Set<String> = []
        return allEntries.compactMap { entry in
            let name = entry.sourceName.isEmpty
                ? entry.source : entry.sourceName
            guard !name.isEmpty, seen.insert(name).inserted
            else { return nil }
            return name
        }
    }

    /// 跨源同剧合并键：标题去空白小写；无标题
    /// 不合并（各自成条，免把无名条目并成一坨）
    var mergeKey: String {
        let key = OwnAccountStore.followTitleKey(title)
        return key.isEmpty ? id : key
    }

    /// 把另一源的同剧条目并入：更新态取或、集数
    /// 取大、封面缺失时补，条目本身进 alternates
    mutating func merge(_ other: FollowDramaItem) {
        alternates.append(contentsOf: other.allEntries)
        hasUpdate = hasUpdate || other.hasUpdate
        newEpisodeCount = max(newEpisodeCount, other.newEpisodeCount)
        if updateBadge.isEmpty { updateBadge = other.updateBadge }
        latestEpisode = max(latestEpisode, other.latestEpisode)
        totalEpisodes = max(totalEpisodes, other.totalEpisodes)
        episode = max(episode, other.episode)
        if coverURL.isEmpty { coverURL = other.coverURL }
        if latestEpisodeText.isEmpty {
            latestEpisodeText = other.latestEpisodeText
        }
        pendingSync = pendingSync || other.pendingSync
    }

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

/// 追剧新集角标共享态：底栏与追剧页共用，按
/// 跨源合并后有更新的剧数算（同剧多源只算一）。
final class FollowBadgeStore: ObservableObject {
    static let shared = FollowBadgeStore()
    @Published var updateCount = 0
    private init() {}
}

/// 追剧页：不使用源隔离——全部支持追剧的源
/// followList 一起拉、同剧跨源合并显示（主条目
/// 优先当前源），每条带源名胶囊。检查更新行放
/// 最上面（对齐安卓 390 简洁小行），下拉同样
/// force 拉云端补推；点条目进主条目源的详情并
/// 对全部源 followSeen 清角标。
struct FollowView: View {
    @EnvironmentObject private var moduleStore: ModuleStore
    @EnvironmentObject private var historyStore: HistoryStore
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
    /// 顶部检查行 busy 态：检查中禁用防连点
    @State private var checking = false

    /// 全部支持追剧的源（当前源排第一，合并时
    /// 主条目优先当前源，点开进当前源详情）
    private var followProviders: [ModuleProvider] {
        let modules = moduleStore.modules.filter {
            $0.enabled && $0.isUsable
        }
        let ordered = modules.sorted { lhs, rhs in
            (lhs.id == moduleStore.currentSourceId ? 0 : 1)
                < (rhs.id == moduleStore.currentSourceId ? 0 : 1)
        }
        return ordered.compactMap { module in
            // 先按 manifest 声明过滤再取 provider：
            // provider(for:) 会建运行时池，不支持
            // 追剧的源不许被追剧页顺手拉起来
            guard module.manifest?.hasFollowCapability == true,
                  let provider = moduleStore.provider(for: module.id)
            else { return nil }
            return provider
        }
    }

    /// 重拉触发键：源增删/启停、切当前源（主条目
    /// 优先序变化）都重拉合并
    private var loadKey: String {
        moduleStore.currentSourceId + "|"
            + moduleStore.modules
                .map { "\($0.id):\($0.enabled ? 1 : 0)" }
                .joined(separator: ",")
    }

    /// 顶部检查更新行（对齐安卓 390：简洁胶囊小行
    /// 放海报流最上面，左标题右「立即检查」）
    private var checkRow: some View {
        Button {
            Task { await load(force: true) }
        } label: {
            HStack {
                Text("检查追剧更新")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if checking {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(checking ? "正在检查…" : "立即检查")
                    .font(.subheadline)
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular, in: Capsule())
        .disabled(checking || followProviders.isEmpty)
        .accessibilityLabel("检查追剧更新")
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
                            checkRow
                            if followProviders.isEmpty {
                                ContentUnavailableView(
                                    "暂无支持追剧的源",
                                    systemImage: "heart.slash",
                                    description: Text(
                                        "装上支持追剧的源后，追的剧会出现在这里。")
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
                            if !followProviders.isEmpty {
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
                        .padding(.horizontal)
                        .padding(.top, 12)
                    }
                    .refreshable { await load(force: true) }
                } else {
                    ScrollView {
                        // 检查更新行在最上面（对齐安卓
                        // 390），海报流在它下面
                        checkRow
                            .padding(.horizontal)
                            .padding(.top, 12)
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
            .task(id: loadKey) {
                await load(force: false)
            }
        }
    }

    private func cell(_ item: FollowDramaItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                CoverFrame(coverURL: item.coverURL, cornerRadius: 10)
                    .coverBlur(source: item.source, explore: false)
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
            // 源名胶囊（对齐安卓 390/历史页样式）：
            // 跨源合并的剧逐个源都标，一眼分清
            if !item.sourceNames.isEmpty {
                HStack(spacing: 4) {
                    ForEach(item.sourceNames, id: \.self) { name in
                        Text(name)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Color.primary.opacity(0.08),
                                in: Capsule()
                            )
                            .lineLimit(1)
                    }
                }
            }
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
        // 进主条目所属源的详情（合并时主条目优先
        // 当前源），不是无条件当前源
        if let provider = moduleStore.provider(for: item.source) {
            DramaDetailView(
                provider: provider,
                item: item.dramaItem(source: item.source)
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
        // 代次守门：源集合/当前源变化后旧结果回来
        // 不许覆盖新合并列表，连拉时后发为准
        loadGeneration += 1
        let generation = loadGeneration
        let key = loadKey
        if force { checking = true }
        defer { if generation == loadGeneration { checking = false } }
        let providers = followProviders
        guard !providers.isEmpty else {
            // 没有支持追剧的源：清残留列表，
            // 空态明确文案才露得出来
            items = []
            loading = false
            loadFailed = false
            FollowBadgeStore.shared.updateCount = 0
            return
        }
        // 全部源并发拉取（追剧不隔离），结果按
        // providers 序（当前源第一）合并
        let results = await withTaskGroup(
            of: (Int, [FollowDramaItem]?).self
        ) { group in
            for (index, provider) in providers.enumerated() {
                group.addTask {
                    guard let result = await provider
                        .followList(force: force) else {
                        return (index, nil)
                    }
                    let tagged = result.items.map { item in
                        var item = item
                        item.source = provider.manifest.id
                        item.sourceName = provider.manifest.name
                        return item
                    }
                    return (index, tagged)
                }
            }
            var collected: [(Int, [FollowDramaItem]?)] = []
            for await entry in group { collected.append(entry) }
            return collected.sorted { $0.0 < $1.0 }
        }
        guard generation == loadGeneration, loadKey == key
        else { return }
        let succeeded = results.compactMap { $0.1 }
        if succeeded.isEmpty {
            // 全源都失败才算加载失败；保留旧列表
            loadFailed = true
            if items.isEmpty {
                showNotice("追剧加载失败，下拉重试")
            }
        } else {
            // 同剧跨源合并：先到（当前源优先）为主
            // 条目，后到同名并入 alternates
            var merged: [FollowDramaItem] = []
            var indexByKey: [String: Int] = [:]
            for entry in succeeded.flatMap({ $0 }) {
                if let index = indexByKey[entry.mergeKey],
                   !merged[index].allEntries.contains(
                       where: { $0.source == entry.source }) {
                    // 只跨源合并：同源同名是两部剧
                    // （如不同季同名），不许并掉一条
                    merged[index].merge(entry)
                } else if indexByKey[entry.mergeKey] != nil {
                    merged.append(entry)
                } else {
                    indexByKey[entry.mergeKey] = merged.count
                    merged.append(entry)
                }
            }
            // 追剧自有账号合并（159）：先增量拉，
            // 远端有、本机源没有的并入显示；墓碑
            // 命中的不显示；本机合并结果推上去
            await OwnAccountStore.shared.pullIncremental(
                historyStore: historyStore)
            let tombKeys = OwnAccountStore.shared
                .followTombstoneKeys()
            merged.removeAll { tombKeys.contains($0.mergeKey) }
            let knownKeys = Set(merged.map(\.mergeKey))
            for record in OwnAccountStore.shared
                .syncedFollowRecords()
            where !knownKeys.contains(
                OwnAccountStore.followTitleKey(record.title)) {
                var item = FollowDramaItem()
                item.source = record.source
                item.sourceName = moduleStore.modules
                    .first { $0.id == record.source }?.name
                    ?? record.source
                item.sourceId = record.dramaId
                item.title = record.title
                item.coverURL = record.cover
                item.episode = Int(record.positionMs)
                item.latestEpisode = Int(record.durationMs)
                item.totalEpisodes = Int(record.durationMs)
                merged.append(item)
            }
            items = merged
            for item in merged {
                OwnAccountStore.shared.pushFollow(
                    source: item.source,
                    sourceId: item.sourceId,
                    title: item.title, cover: item.coverURL,
                    knownEpisodes: item.episode,
                    latestEpisodes: max(
                        item.latestEpisode, item.totalEpisodes),
                    alternates: item.alternates.map {
                        "\($0.source):\($0.sourceId)"
                    })
            }
            // 角标按合并后有更新的剧数算：同剧多源
            // 更新只算一部，不重复计数
            FollowBadgeStore.shared.updateCount =
                merged.filter(\.hasUpdate).count
            loadFailed = false
            if succeeded.count < providers.count {
                showNotice("部分源追剧加载失败，下拉重试")
            } else {
                notice = nil
            }
        }
        loading = false
    }

    private func markSeen(_ item: FollowDramaItem) async {
        let seenKey = item.id
        guard item.hasUpdate,
              !seenUpdateIds.contains(seenKey) else { return }
        // await 前先本地标记：并发/重进同一条目
        // 只扣一次角标
        seenUpdateIds.insert(seenKey)
        // 合并剧对全部源清更新态，免得下次拉取
        // 另一源的 hasUpdate 又把角标顶回来
        for entry in item.allEntries {
            await moduleStore.provider(for: entry.source)?
                .followSeen(sourceId: entry.sourceId)
        }
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index].hasUpdate = false
            items[index].newEpisodeCount = 0
            items[index].updateBadge = ""
            for alternate in items[index].alternates.indices {
                items[index].alternates[alternate].hasUpdate = false
                items[index].alternates[alternate].newEpisodeCount = 0
                items[index].alternates[alternate].updateBadge = ""
            }
        }
        FollowBadgeStore.shared.updateCount = max(
            0, FollowBadgeStore.shared.updateCount - 1
        )
    }

    private func unfollow(_ item: FollowDramaItem) {
        guard !unfollowingIds.contains(item.id) else { return }
        Haptics.selection()
        // busy 态：格上转圈 + 菜单禁用，防连点
        // 重复发取消请求
        unfollowingIds.insert(item.id)
        Task {
            defer { unfollowingIds.remove(item.id) }
            // 追剧不隔离：合并剧取消时全部源一起
            // 取消，只取消一个源下次拉取还会回来。
            // 收藏不跟着删（收藏按源隔离，独立存在）
            var allSucceeded = true
            for entry in item.allEntries {
                guard let provider = moduleStore
                    .provider(for: entry.source) else {
                    allSucceeded = false
                    continue
                }
                let drama = entry.dramaItem(source: entry.source)
                if await provider.setFollow(
                    drama: drama, followed: false
                ) == nil {
                    allSucceeded = false
                }
            }
            if allSucceeded {
                OwnAccountStore.shared
                    .pushFollowTombstone(title: item.title)
                items.removeAll { $0.id == item.id }
                if item.hasUpdate {
                    FollowBadgeStore.shared.updateCount = max(
                        0, FollowBadgeStore.shared.updateCount - 1
                    )
                }
            } else {
                showNotice("取消追剧失败，请重试")
                await load(force: false)
            }
        }
    }
}
