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
    var platform = ""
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
    var id: String { "\(source):\(platform):\(sourceId)" }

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
        item.platform = JSON.dictString(dict["platform"])
        if item.platform.isEmpty {
            item.platform = JSON.dictString(dict["accountId"])
        }
        // 平台不在 parse 猜前缀（181）：宿主不
        // 硬编码平台名，provider 按 manifest
        // 槽位声明派生（followList 里补）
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
            sourceId: sourceId, platform: platform,
            title: title, desc: "",
            coverURL: coverURL,
            totalEpisodes: max(totalEpisodes, latestEpisode)
        )
    }
}

/// 追剧拉取目标（193 共存防重复）：多账号源
/// 的平台已有单源装好时跳过该平台，只走
/// 单源一份，不双打官方；未覆盖平台逐槽
/// 拉取。单源/其他源一个目标带本家槽位
struct FollowTarget {
    let provider: ModuleProvider
    let accountId: String
}

enum FollowTargets {
    static func build(
        modules: [InstalledModule],
        currentSourceId: String,
        providerFor: (String) -> ModuleProvider?
    ) -> [FollowTarget] {
        let usable = modules.filter {
            $0.enabled && $0.isUsable
        }
        let covered = Set(usable.filter {
            $0.manifest?.hasSingleAccount == true
        }.map(\.id))
        let ordered = usable.sorted { lhs, rhs in
            (lhs.id == currentSourceId ? 0 : 1)
                < (rhs.id == currentSourceId ? 0 : 1)
        }
        var targets: [FollowTarget] = []
        for module in ordered {
            guard module.manifest?
                    .hasFollowCapability == true,
                  let provider = providerFor(module.id)
            else { continue }
            if module.manifest?.hasMultiAccount == true {
                let slots = module.manifest?
                    .accountSlots ?? []
                if slots.isEmpty {
                    targets.append(FollowTarget(
                        provider: provider, accountId: ""))
                } else {
                    for slot in slots
                    where !covered.contains(slot.id) {
                        targets.append(FollowTarget(
                            provider: provider,
                            accountId: slot.id))
                    }
                }
            } else {
                targets.append(FollowTarget(
                    provider: provider,
                    accountId: module.manifest?
                        .singleAccountSlot?.id ?? ""))
            }
        }
        return targets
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
    /// 上次成功拉取时刻：切回追剧页/回前台
    /// 超过节流窗才重拉（181 切回不刷新；
    /// 节流防频繁切页扇出打各源）
    @State private var lastLoadedAt: Date?
    @Environment(\.scenePhase) private var scenePhase
    /// 多选取消追剧（182）：逐条取消逐条墓碑，
    /// 不做一键清空
    @State private var selecting = false
    @State private var selectedIds: Set<String> = []

    /// 全部支持追剧的源（当前源排第一，合并时
    /// 主条目优先当前源，点开进当前源详情）
    private var followProviders: [FollowTarget] {
        FollowTargets.build(
            modules: moduleStore.modules,
            currentSourceId: moduleStore.currentSourceId,
            providerFor: { moduleStore.provider(for: $0) })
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
                                Group {
                                    if selecting {
                                        Button {
                                            toggleSelected(item.id)
                                        } label: {
                                            cell(item)
                                        }
                                    } else {
                                        NavigationLink {
                                            destination(item)
                                        } label: {
                                            cell(item)
                                        }
                                    }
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
                if selecting {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") {
                            selecting = false
                            selectedIds = []
                        }
                        .frame(minWidth: 44, minHeight: 44)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(
                            "取消追剧(\(selectedIds.count))",
                            role: .destructive
                        ) {
                            deleteSelected()
                        }
                        .disabled(selectedIds.isEmpty
                            || !unfollowingIds.isEmpty)
                        .frame(minWidth: 44, minHeight: 44)
                    }
                } else if !items.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("选择") {
                            selecting = true
                            selectedIds = []
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("多选取消追剧")
                    }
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
            .task(id: loadKey) {
                await load(force: false)
            }
            .onChange(of: items) { _, _ in
                selectedIds = selectedIds.intersection(
                    items.map(\.id))
            }
            .onAppear { refreshIfStale() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshIfStale() }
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
        .overlay(alignment: .topLeading) {
            if selecting {
                Image(systemName: selectedIds.contains(item.id)
                    ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(
                        selectedIds.contains(item.id)
                            ? Color.accentColor : .white)
                    .background(.black.opacity(0.35),
                                in: Circle())
                    .padding(5)
            }
        }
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

    private func refreshIfStale() {
        guard !checking else { return }
        if let lastLoadedAt,
           Date().timeIntervalSince(lastLoadedAt) < 60 {
            return
        }
        Task { await load(force: false) }
    }

    /// 总账本追剧缓存条目（182）：源不可用/
    /// 全源失败时仍显示本地合并缓存；备选源
    /// 从 chapterId 还原，取消时全源一起取消
    private func syncedOnlyItems(
        excludingKeys: Set<String> = []
    ) -> [FollowDramaItem] {
        let tombKeys = OwnAccountStore.shared
            .followTombstoneKeys()
        var result: [FollowDramaItem] = []
        for record in OwnAccountStore.shared
            .syncedFollowRecords() {
            let key = OwnAccountStore
                .followTitleKey(record.title)
            guard !key.isEmpty,
                  !excludingKeys.contains(key),
                  !tombKeys.contains(key) else { continue }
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
            for part in record.chapterId.split(separator: ",") {
                let text = String(part)
                guard let colon = text.firstIndex(of: ":")
                else { continue }
                var alternate = FollowDramaItem()
                alternate.source = String(text[..<colon])
                alternate.sourceId = String(
                    text[text.index(after: colon)...])
                alternate.sourceName = moduleStore.modules
                    .first { $0.id == alternate.source }?.name
                    ?? alternate.source
                alternate.title = record.title
                alternate.coverURL = record.cover
                if !alternate.source.isEmpty,
                   !alternate.sourceId.isEmpty {
                    item.alternates.append(alternate)
                }
            }
            result.append(item)
        }
        return result
    }

    private func toggleSelected(_ id: String) {
        Haptics.selection()
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    /// 多选取消逐条墓碑（182）：每条合并剧
    /// 全源取消成功才发该条墓碑，失败的保留
    private func deleteSelected() {
        let targets = items.filter {
            selectedIds.contains($0.id)
        }
        guard !targets.isEmpty else { return }
        selecting = false
        selectedIds = []
        Task {
            var done = 0
            for item in targets {
                if await performUnfollow(item) {
                    done += 1
                }
            }
            showNotice(done == targets.count
                ? "已取消追剧 \(done) 条"
                : "已取消 \(done)/\(targets.count) 条，失败的保留可重试")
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
            // 没有支持追剧的源：显示总账本本地
            // 合并缓存（182），不把追剧藏没
            items = syncedOnlyItems()
            loading = false
            loadFailed = false
            FollowBadgeStore.shared.updateCount =
                items.filter(\.hasUpdate).count
            return
        }
        // 全部源并发拉取（追剧不隔离），结果按
        // providers 序（当前源第一）合并
        let results = await withTaskGroup(
            of: (Int, String, [FollowDramaItem]?).self
        ) { group in
            for (index, target) in providers.enumerated() {
                group.addTask {
                    let provider = target.provider
                    guard let result = await provider
                        .followList(
                            force: force,
                            accountId: target.accountId)
                    else {
                        return (index, provider.manifest.id, nil)
                    }
                    let tagged = result.items.map { item in
                        var item = item
                        // 归属归一（193）：旧源条目
                        // 平台单源已装时记单源，
                        // 取消/详情走单源不重复
                        item.source = ModuleManifest
                            .canonicalModuleId(
                                source: provider.manifest.id,
                                platform: item.platform)
                        item.sourceName = item.source
                            == provider.manifest.id
                            ? provider.manifest.name
                            : item.source
                        return item
                    }
                    return (index, provider.manifest.id, tagged)
                }
            }
            var collected:
                [(Int, String, [FollowDramaItem]?)] = []
            for await entry in group { collected.append(entry) }
            return collected.sorted { $0.0 < $1.0 }
        }
        let failedSources = Set(
            results.filter { $0.2 == nil }.map(\.1))
        guard generation == loadGeneration, loadKey == key
        else { return }
        let succeeded = results.compactMap { $0.2 }
        if succeeded.isEmpty {
            // 全源都失败才算加载失败；保留旧列表，
            // 旧列表也空时用总账本缓存兜底
            if items.isEmpty {
                items = syncedOnlyItems()
            }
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
                       where: {
                           $0.source == entry.source
                               && $0.platform == entry.platform
                       }) {
                    // 跨源/同源不同平台合并（180 爱
                    // 优腾三平台同剧一条）；同源同平
                    // 台同名不并
                    merged[index].merge(entry)
                } else if indexByKey[entry.mergeKey] != nil {
                    merged.append(entry)
                } else {
                    indexByKey[entry.mergeKey] = merged.count
                    merged.append(entry)
                }
            }
            // 部分源失败不整批消失（181）：失败源
            // 的旧条目保留并入（同剧已在新合并里
            // 的把失败源条目补回 alternates），
            // 只成功源的新结果替换其旧条目
            if !failedSources.isEmpty {
                for old in items {
                    let retained = old.allEntries.filter {
                        failedSources.contains($0.source)
                    }
                    guard !retained.isEmpty else { continue }
                    if let index = merged.firstIndex(
                        where: { $0.mergeKey == old.mergeKey }) {
                        for entry in retained
                        where !merged[index].allEntries.contains(
                            where: {
                                $0.source == entry.source
                                    && $0.platform
                                        == entry.platform
                                    && $0.sourceId
                                        == entry.sourceId
                            }) {
                            merged[index].merge(entry)
                        }
                    } else {
                        var kept = retained[0]
                        kept.alternates =
                            Array(retained.dropFirst())
                        kept.hasUpdate = old.hasUpdate
                        kept.newEpisodeCount =
                            old.newEpisodeCount
                        kept.updateBadge = old.updateBadge
                        merged.append(kept)
                    }
                }
            }
            // 追剧自有账号合并（159）：先增量拉，
            // 远端有、本机源没有的并入显示；墓碑
            // 命中的不显示；本机合并结果推上去
            await OwnAccountStore.shared.pullIncremental(
                historyStore: historyStore)
            // await 后代次复查（182）：期间切源/
            // 重拉时旧合并结果不覆盖、不推回总账本
            guard generation == loadGeneration,
                  loadKey == key else {
                loading = false
                return
            }
            let tombKeys = OwnAccountStore.shared
                .followTombstoneKeys()
            merged.removeAll { tombKeys.contains($0.mergeKey) }
            let knownKeys = Set(merged.map(\.mergeKey))
            merged += syncedOnlyItems(
                excludingKeys: knownKeys)
            items = merged
            lastLoadedAt = Date()
            // 只推变化（181 全量 push 刷时间戳复活
            // 取消）：与本机已同步记录逐项比对，
            // 无变化不 push——旧版每次进页全量
            // push 把 updatedAt 刷成现在，他设备
            // 刚取消的墓碑被旧活记录盖回去
            let syncedByKey = Dictionary(
                OwnAccountStore.shared.syncedFollowRecords()
                    .map {
                        (OwnAccountStore.followTitleKey(
                            $0.title), $0)
                    },
                uniquingKeysWith: { first, _ in first })
            for item in merged {
                let alternates = item.alternates.map {
                    "\($0.source):\($0.sourceId)"
                }
                let latest = max(
                    item.latestEpisode, item.totalEpisodes)
                if let old = syncedByKey[item.mergeKey],
                   old.source == item.source,
                   old.dramaId == item.sourceId,
                   Int(old.positionMs) == item.episode,
                   Int(old.durationMs) == latest,
                   old.cover == item.coverURL,
                   old.chapterId == String(
                       alternates.joined(separator: ",")
                           .prefix(256)) {
                    continue
                }
                OwnAccountStore.shared.pushFollow(
                    source: item.source,
                    sourceId: item.sourceId,
                    title: item.title, cover: item.coverURL,
                    knownEpisodes: item.episode,
                    latestEpisodes: latest,
                    alternates: alternates)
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
.followSeen(sourceId: entry.sourceId,
                            accountId: entry.platform)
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
        Task {
            if await performUnfollow(item) == false {
                showNotice("取消追剧失败，请重试")
                await load(force: false)
            }
        }
    }

    /// 取消一条合并追剧（182 多选逐条调用）：
    /// 全部源成功才发该条墓碑并移出列表
    @discardableResult
    private func performUnfollow(
        _ item: FollowDramaItem
    ) async -> Bool {
        guard !unfollowingIds.contains(item.id) else {
            return false
        }
        Haptics.selection()
        unfollowingIds.insert(item.id)
        defer { unfollowingIds.remove(item.id) }
        // 追剧不隔离：合并剧取消时全部源一起
        // 取消，只取消一个源下次拉取还会回来。
        // 收藏不跟着删（收藏按源隔离，独立存在）
        var allSucceeded = true
        for entry in item.allEntries {
            // 源卸载/停用（182）：总账本墓碑为
            // 准直接取消，不让缓存条目永远删不掉；
            // 源回来时墓碑仍挡官方旧追剧复活
            guard let provider = moduleStore
                .provider(for: entry.source) else {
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
        }
        return allSucceeded
    }

}
