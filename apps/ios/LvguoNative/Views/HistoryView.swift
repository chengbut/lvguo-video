import SwiftUI

/// 历史页：当前模块的观看记录——搜索 + 今天/昨天/更早
/// 分段的海报网格（封面 2:3、集数进度条、「看到第 X 集 /
/// 共 Y 集」文案、来源标签），点条目进详情页，封面按钮
/// 直接续播。锁定模式（lockedFavoritesOnly）为收藏页签，
/// 只显示收藏；历史页签显示全部。
/// 历史页全屏呈现单值（181）：播放页与网页
/// 播放共用一个 fullScreenCover。旧版同视图
/// 挂两个 cover 只有一个呈现位，后挂的网页
/// 播放顶掉播放页，截流切原生/原生回网页都
/// 靠时序赌呈现；合并单值枚举后必弹
private enum HistoryLaunch: Identifiable {
    case player(
        request: PlaybackRequest,
        session: PlaybackSession?,
        resolve: (() async -> PlaybackRequest?)?)
    case web(WebPlaybackTarget)

    var id: String {
        switch self {
        case .player(let request, _, _):
            return "player-" + request.title
                + "-\(request.startPosition)"
        case .web(let target):
            return "web-\(target.id.uuidString)"
        }
    }
}

struct HistoryView: View {
    @EnvironmentObject private var moduleStore: ModuleStore
    @EnvironmentObject private var historyStore: HistoryStore
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var tabSelection: TabSelectionStore
    @State private var notice: String?
    /// toast 序号：同文案连点重新呈现/计时
    @State private var noticeSeq = 0
    @State private var resumingStationId: String?
    /// 单 cover 呈现位（181，见 HistoryLaunch）
    @State private var launch: HistoryLaunch?
    @State private var lastWebTarget: WebPlaybackTarget?
    @State private var query = ""
    /// 收藏锁定模式（2.2.21）：true = 收藏页签，只显
    /// 示收藏；false = 历史页签，显示全部。默认 false，
    /// 历史页签不用传参
    let lockedFavoritesOnly: Bool
    /// 多选删除（182）：去掉一键清空，历史/
    /// 收藏只单个/多选逐条删除逐条墓碑
    @State private var selecting = false
    @State private var selectedIds: Set<String> = []

    init(lockedFavoritesOnly: Bool = false) {
        self.lockedFavoritesOnly = lockedFavoritesOnly
    }

    private var favoritesOnly: Bool {
        lockedFavoritesOnly
    }

    var body: some View {
        NavigationStack {
            stationContent
            // notice 改底部 toast 不挡触摸、定时
            // 清除：旧版顶部红字常驻不消失
            .overlay(alignment: .bottom) {
                if let notice {
                    Text(notice)
                        .font(.footnote)
                        .padding(12)
                        .glassEffect(
                            .regular.tint(.red.opacity(0.08)),
                            in: RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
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
            // 切源清旧提示，不串到新源页面
            .onChange(of: moduleStore.currentSourceId) { _, _ in
                notice = nil
                selecting = false
                selectedIds = []
            }
            .onChange(of: historyStore.entries.count) { _, _ in
                selectedIds = selectedIds.intersection(
                    historyStore.entries.map(\.dramaId))
            }
            .navigationTitle(favoritesOnly ? "收藏" : "历史")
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
                            favoritesOnly
                                ? "取消收藏(\(selectedIds.count))"
                                : "删除(\(selectedIds.count))",
                            role: .destructive
                        ) {
                            deleteSelected()
                        }
                        .disabled(selectedIds.isEmpty)
                        .frame(minWidth: 44, minHeight: 44)
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("选择") {
                            selecting = true
                            selectedIds = []
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("多选删除")
                    }
                }
            }
            .fullScreenCover(
                item: $launch,
                onDismiss: reportWebSession
            ) { launch in
                switch launch {
                case .player(let request, let session,
                             let resolve):
                    PlayerPage(
                        request: request, session: session,
                        initialResolve: resolve)
                        .coverSwipeBack()
                case .web(let target):
                    WebPlaybackView(target: target)
                        .coverSwipeBack()
                }
            }
        }
    }

    private enum Period: String, CaseIterable {
        case today = "今天"
        case yesterday = "昨天"
        case earlier = "更早"
    }

    /// 一次分桶（批次 B）：今天/昨天边界只算一次，
    /// 不再每条记录重建 Calendar 与 startOfDay，
    /// 也不再按时段把 visible 反复 filter 三遍
    private func grouped(
        _ visible: [StationHistoryEntry]
    ) -> [(period: Period, rows: [StationHistoryEntry])] {
        let calendar = Calendar.current
        let startToday = calendar.startOfDay(for: Date())
        let startYesterday = calendar.date(
            byAdding: .day, value: -1, to: startToday
        ) ?? startToday
        var buckets: [Period: [StationHistoryEntry]] = [:]
        for entry in visible {
            let period: Period = entry.updatedAt >= startToday
                ? .today
                : (entry.updatedAt >= startYesterday ? .yesterday : .earlier)
            buckets[period, default: []].append(entry)
        }
        return Period.allCases.compactMap { period in
            buckets[period].map { (period: period, rows: $0) }
        }
    }

    private func platformName(_ platform: String) -> String {
        switch platform {
        case "tencent": return "腾讯视频"
        case "iqiyi": return "爱奇艺"
        case "youku": return "优酷"
        default: return platform
        }
    }

    /// 网页播放关页回传会话（180）：与详情页同
    /// 口径，页内刷新/重登的 cookie 交回源存档
    private func reportWebSession() {
        guard let target = lastWebTarget,
              !target.accountId.isEmpty,
              let provider = moduleStore.provider(
                  for: target.moduleId) else { return }
        lastWebTarget = nil
        Task { @MainActor in
            let store = ModuleWebDataStore.store(
                for: target.moduleId)
            let all = await store.httpCookieStore.allCookies()
            let box = ModuleLoginSessionBox(
                moduleId: target.moduleId)
            box.accountId = target.accountId
            box.cookieDomains = target.cookieDomains.isEmpty
                ? SessionSyncCoordinator.shared
                    .cachedCookieDomains(
                        moduleId: target.moduleId,
                        slotId: target.accountId)
                : target.cookieDomains
            box.update(all)
            let payload = box.payload
            let header = payload["cookie"] as? String ?? ""
            box.discard()
            guard !header.isEmpty else { return }
            // 指纹去重与详情页同口径（181 核实
            // 180 回传存在，补齐）：cookie 没变且
            // 非需重登不重复 pullSession；仅真登
            // 录才记指纹，pending 下次继续交回
            let fingerprint =
                CryptoUtils.sha256Hex(Data(header.utf8))
            let key = "webSessionReported:"
                + target.moduleId + ":" + target.accountId
            if !target.needsRelogin,
               UserDefaults.standard.string(forKey: key)
                   == fingerprint {
                return
            }
            let result = await provider.pullSession(
                payload: payload)
            if (result?["loggedIn"] as? Bool) == true {
                UserDefaults.standard.set(
                    fingerprint, forKey: key)
            }
        }
    }

    private func sourceName(_ sourceId: String) -> String {
        moduleStore.modules.first { $0.id == sourceId }?.name ?? sourceId
    }

    /// 当前站源名（2.3.1）：跟随当前模块；没有可用
    /// 模块时落到「站源」，不留空名
    private var currentStationName: String {
        moduleStore.currentModule?.name ?? "站源"
    }

    /// 按当前源过滤（2.3.1）：站源只显示当前模块的
    /// 条目；没有当前模块时不过滤（全部显示，点进
    /// 去按条目提示模块不在）
    private func matches(
        _ entry: StationHistoryEntry, keyword: String
    ) -> Bool {
        // build262 隔离：未勾选共用的异源历史绝不
        // 串入；勾选源之间才合并可见（首页网格/
        // 历史/收藏三处同口径，visible 已合并）
        if !SharedLibrary.isVisible(
            entrySource: entry.canonicalized().source,
            currentSource: moduleStore.currentSourceId,
            shared: Set(settings.sharedHistorySources)) {
            return false
        }
        // 收藏过滤（2.2.21）：锁定模式只显示收藏，
        // 与按源分开叠加生效；历史模式不过滤，显示全部
        if favoritesOnly, !entry.favorite {
            return false
        }
        if keyword.isEmpty { return true }
        return entry.title.lowercased().contains(keyword)
            || sourceName(entry.source).lowercased().contains(keyword)
            || entry.platform.lowercased().contains(keyword)
            || platformName(entry.platform)
                .lowercased().contains(keyword)
    }

    /// 多选删除逐条墓碑（182）：收藏页逐条
    /// 取消收藏（每条发收藏墓碑），历史页逐条
    /// 删除（每条记删除墓碑并排队推总账本）；
    /// 不做一键清空
    private func deleteSelected() {
        let ids = selectedIds.intersection(
            historyStore.entries.map(\.dramaId))
        guard !ids.isEmpty else { return }
        Haptics.selection()
        if favoritesOnly {
            for dramaId in ids {
                historyStore.setFavorite(
                    dramaId: dramaId, favorite: false)
            }
            showNotice("已取消收藏 \(ids.count) 条")
        } else {
            historyStore.removeMany(dramaIds: ids)
            showNotice("已删除 \(ids.count) 条记录")
        }
        selecting = false
        selectedIds = []
    }

    private func toggleSelected(_ dramaId: String) {
        Haptics.selection()
        if selectedIds.contains(dramaId) {
            selectedIds.remove(dramaId)
        } else {
            selectedIds.insert(dramaId)
        }
    }

    @ViewBuilder
    private var stationContent: some View {
        VStack(spacing: 12) {
            searchField
            stationGrid
        }
        .onAppear {
            // 打开历史增量拉（159，自带节流）
            Task { @MainActor in
                await OwnAccountStore.shared.pullIncremental(
                    historyStore: historyStore)
            }
            // 历史封面预取（修复轮 15，F4；批次 B 收窄）：
            // 只预取当前源（锁定模式再只取收藏）的封面，
            // 不再把其他源的封面也全量拉一遍
            // 只预取首屏窗口 42 张：旧版全量条目
            // （可达上千）低优先排队长驻闸门，后续
            // 网格封面预取全排在它后面
            CoverImageCache.prefetch(
                urls: Array(
                    SharedLibrary.mergeForDisplay(
                        historyStore.entries,
                        currentSource:
                            moduleStore.currentSourceId,
                        shared: Set(
                            settings.sharedHistorySources)
                    ).lazy.filter {
                        !favoritesOnly || $0.favorite
                    }.compactMap { CoverURL.make($0.coverURL) }
                        .prefix(42)
                )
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
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(minHeight: 44)
        // 内容层搜索框不用液态玻璃（玻璃只留浮层）：
        // 次级底色 + 细描边，观感仍是原生搜索框
        .background(
            Color.primary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .padding(.horizontal)
    }

    @ViewBuilder
    private var stationGrid: some View {
        let keyword = query
            .trimmingCharacters(in: .whitespaces).lowercased()
        let visible = SharedLibrary.mergeForDisplay(
            historyStore.entries,
            currentSource: moduleStore.currentSourceId,
            shared: Set(settings.sharedHistorySources)
        ).filter {
            matches($0, keyword: keyword)
        }
        if visible.isEmpty {
            if favoritesOnly {
                ContentUnavailableView(
                    "暂无收藏",
                    systemImage: "star",
                    description: Text("「\(currentStationName)」还没有收藏的剧。在详情页点星标收藏。")
                )
            } else if !historyStore.entries.contains(
                where: {
                    SharedLibrary.isVisible(
                        entrySource: $0.canonicalized().source,
                        currentSource:
                            moduleStore.currentSourceId,
                        shared: Set(
                            settings.sharedHistorySources))
                }
            ) {
                ContentUnavailableView(
                    "「\(currentStationName)」还没有观看记录",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("从「\(currentStationName)」看过的剧会出现在这里。")
                )
            } else {
                ContentUnavailableView(
                    "没有匹配的观看记录",
                    systemImage: "magnifyingglass",
                    description: Text("换个关键词试试。")
                )
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(grouped(visible), id: \.period.rawValue) { period, rows in
                        VStack(alignment: .leading, spacing: 10) {
                                Text(period.rawValue)
                                    .font(.headline)
                                LazyVGrid(
                                    // build265 界面模式真
                                    // 生效：大布局历史卡
                                    // 放宽，与首页同口径
                                    columns: [GridItem(
                                        .adaptive(
                                            minimum: appearance
                                                .prefersLargeLayout
                                                ? 148 : 104),
                                        spacing: 12)],
                                    spacing: 14
                                ) {
                                    ForEach(rows) { entry in
                                        Group {
                                            if selecting {
                                                Button {
                                                    toggleSelected(
                                                        entry.dramaId)
                                                } label: {
                                                    historyCell(entry)
                                                }
                                            } else {
                                                NavigationLink {
                                                    stationDestination(entry)
                                                } label: {
                                                    historyCell(entry)
                                                }
                                            }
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
                                                OwnSyncCoordinator.shared
                                                    .noteDeleted(
                                                        dramaIds: [entry.dramaId]
                                                    )
                                                historyStore.remove(dramaId: entry.dramaId)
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
            // build262 停稳导航栏出现
            .onScrollPhaseChange { _, phase in
                if phase == .idle {
                    tabSelection.setTabBarExpanded(true)
                }
            }
            // 切源回顶（2.3.1）：源一切换即重建滚动容器、回到顶部
            .id("history-station-\(moduleStore.currentSourceId)")
        }
    }

    /// 历史条目直接续播（修复轮 26）：先取详情定续播
    /// 集与会话（快），媒体取址进播放页后再做（延迟
    /// 首播），不必先进详情页再点一次继续播放
    private func showNotice(_ text: String) {
        noticeSeq += 1
        notice = text
    }

    /// 截流会话共享状态（181，同详情页口径）
    private final class CapturedBox {
        var latestPosition = 0.0
        var refreshAttempts = 0
        var webFallbackPresented = false
        /// 本地流取流账（同详情页）：同集只重取
        /// 一次、重取同址不重播，之后按契约回网页
        var localTracker = LocalStreamFallbackTracker()
    }

    private func requestFromPlan(
        _ plan: MediaPlan, provider: ModuleProvider,
        title: String, start: Double,
        platformId: String = ""
    ) -> PlaybackRequest? {
        guard plan.lockedInfo == nil, plan.external == nil,
              plan.isPlayable else { return nil }
        let variants = plan.variants.filter(\.isPlayable)
            .map { variant in
                PlaybackVariant(
                    quality: variant.quality,
                    url: URL(string: variant.url),
                    backupUrls: variant.backupUrls
                        .compactMap { URL(string: $0) },
                    playlistText: variant.playlistText.isEmpty
                        ? nil : variant.playlistText,
                    headers: variant.headers,
                    lineName: variant.lineName,
                    siteId: variant.siteId,
                    decryptionKeyHex:
                        variant.decryptionKeyHex)
            }
        return PlaybackRequest(
            url: URL(string: plan.url),
            backupUrls: plan.backupUrls
                .compactMap { URL(string: $0) },
            playlistText: plan.playlistText.isEmpty
                ? nil : plan.playlistText,
            headers: plan.headers,
            title: title,
            startPosition: start,
            variants: variants,
            quality: plan.quality,
            lineName: plan.lineName,
            siteId: plan.siteId,
            sourceId: provider.manifest.id,
            platformId: platformId,
            expectedDuration: Double(plan.durationMs) / 1000,
            decryptionKeyHex: plan.decryptionKeyHex
        ).applyingHost403Preference(
            logContext: "历史截流起播")
    }

    /// 组装网页播放目标（181）：预期时长/网页
    /// 进度回写/截流切原生统一装配
    private func makeWebTarget(
        provider: ModuleProvider, plan: MediaPlan,
        ext: ExternalPlayback, drama: DramaItem,
        chapters: [ChapterItem], index: Int,
        start: Double, entry: StationHistoryEntry
    ) -> WebPlaybackTarget? {
        guard chapters.indices.contains(index),
              var target = WebPlaybackTarget.make(
                provider: provider, ext: ext,
                title: "\(drama.title) · "
                    + chapters[index].episodeLabel)
        else { return nil }
        target.historyStart = start
        target.webTrialOnly =
            chapters[index].webTrialOnly
        // 源预期时长（198）可信时不被计划/历史
        // 覆盖：源 chapter 真值优先于文案估算
        // 202 同详情页：只认 >420 可信预期，
        // 历史分段时长不冒充预期（优酷续播
        // 入口预期被 196 秒分段污染归零）
        if target.expectedDuration <= 420 {
            let planDur = Double(plan.durationMs) / 1000
            let histDur = entry.episodeIndex == index
                ? entry.duration : 0
            let textDur = WebPlaybackTarget
                .parseDurationText(drama.durationText)
            target.expectedDuration =
                [planDur, histDur, textDur]
                    .first { $0 > 420 } ?? 0
        }
        target.onWebProgress = { [self] position, duration in
            guard settings.recordHistory else { return }
            var updated = entry
            updated.episodeIndex = index
            updated.episodeLabel =
                chapters[index].episodeLabel
            updated.position = position
            updated.duration = duration
            updated.updatedAt = Date()
            historyStore.record(updated)
        }
        target.onCaptured = { [self] request in
            let session = makeCapturedSession(
                provider: provider, drama: drama,
                chapters: chapters, startIndex: index,
                entry: entry,
                start: request.startPosition)
            launch = nil
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 0.4
            ) {
                guard launch == nil else { return }
                launch = .player(
                    request: request, session: session,
                    resolve: nil)
            }
        }
        // 集表与切集（223）：历史续播入口同样
        // 有完整集表（续播前已取详情），选集/
        // 上下集/自动连播与详情入口同口径，
        // 不用降级。已在网页线留在网页线切集、
        // 起始 0、不预取邻集，理由见详情页
        // makeWebTarget；进度回写仍按原历史条目
        // 推进集号，关页续播接得上新集
        target.episodeLabels = chapters.map(\.episodeLabel)
        target.episodeIndex = index
        target.resolveEpisode = { [self] targetIndex in
            guard chapters.indices.contains(targetIndex)
            else { return .failed("没有这一集") }
            do {
                let plan = try await provider
                    .resolveMedia(
                        drama: drama,
                        chapter: chapters[targetIndex],
                        index: targetIndex,
                        total: chapters.count)
                if plan.lockedInfo != nil {
                    return .failed("该集已锁定")
                }
                guard let ext = plan.external else {
                    DiaryStore.shared.add(
                        "历史网页切集无 external：源"
                            + "没给网页地址，留在本集")
                    return .failed(
                        "这一集源没给网页播放地址")
                }
                guard let next = makeWebTarget(
                    provider: provider, plan: plan,
                    ext: ext, drama: drama,
                    chapters: chapters,
                    index: targetIndex, start: 0,
                    entry: entry)
                else {
                    return .failed(
                        "源没有返回可打开的播放地址")
                }
                return .target(next)
            } catch {
                if error.lockedEpisodeInfo != nil {
                    return .failed("该集已锁定")
                }
                return .failed(error.localizedDescription)
            }
        }
        return target
    }

    /// 原生页切回网页页（181）：lastWebTarget
    /// 呈现前才写，播放页 onDismiss 不提前
    /// 消费新网页目标的会话回传
    private func presentWebAfterPlayer(
        _ target: WebPlaybackTarget
    ) {
        launch = nil
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.45
        ) {
            guard launch == nil else { return }
            lastWebTarget = target
            launch = .web(target)
        }
    }

    /// 截流后选集/连播/刷新取址（181）：回流
    /// 地址原生播，回 external 切网页重新截流
    private func resolveCapturedEpisode(
        provider: ModuleProvider, drama: DramaItem,
        chapters: [ChapterItem], index: Int,
        start: Double, entry: StationHistoryEntry,
        session: PlaybackSession,
        box: CapturedBox? = nil,
        allowLocalStream: Bool = true,
        feedback: (forceRefresh: Bool,
                   failedSiteId: String,
                   failedLineName: String)? = nil
    ) async -> (PlaybackRequest?, Bool) {
        guard chapters.indices.contains(index)
        else { return (nil, false) }
        do {
            let plan = try await provider.resolveMedia(
                drama: drama, chapter: chapters[index],
                index: index, total: chapters.count,
                forceRefresh: feedback?.forceRefresh
                    ?? false,
                failedSiteId: feedback?.failedSiteId
                    ?? "",
                failedLineName: feedback?.failedLineName
                    ?? "")
            if let locked = plan.lockedInfo {
                session.lastLockedEpisode = locked
                session.lastError = "该集已锁定"
                return (nil, false)
            }
            if let ext = plan.external {
                // 211 学红果：选集/连播/刷新先
                // localStream 本地播，失败回网页。
                // 本轮同详情页补契约的另一半
                // （fallback:"web"、只重取一次）：
                // 旧版刷新时无条件再取流，续播入口
                // 进的本地流全线失败后，源缓存原样
                // 回同一批死地址重播，空转在本地页、
                // 轮不到网页线。现在记账把关——同集
                // 取满两次、或重取全是已失败地址，
                // 就不再交给引擎，落到下面的网页线
                // （同集同进度，start 原样带过去）
                var webReason = allowLocalStream
                    ? "本地取流未成" : "失败页回网页"
                if allowLocalStream,
                   box?.localTracker.canFetch(
                       index: index) == false {
                    webReason = "本地流重取一次后仍全线失败"
                } else if allowLocalStream,
                   let local = await LocalStreamPlayback
                    .attempt(
                        provider: provider, ext: ext,
                        drama: drama,
                        chapter: chapters[index],
                        index: index,
                        title: "\(drama.title) · "
                            + chapters[index]
                                .episodeLabel,
                        start: start) {
                    if let box,
                       let giveUp = box.localTracker
                           .accept(local, index: index) {
                        webReason = giveUp
                    } else {
                        return (local, false)
                    }
                }
                guard let target = makeWebTarget(
                    provider: provider, plan: plan,
                    ext: ext, drama: drama,
                    chapters: chapters, index: index,
                    start: start, entry: entry)
                else {
                    session.lastError =
                        "源没有返回可打开的播放地址"
                    return (nil, false)
                }
                session.lastError = "正在打开网页播放…"
                DiaryStore.shared.add(
                    "历史本地流回网页线：第 "
                        + "\(chapters[index].episodeLabel) 集"
                        + " 原因=\(webReason)"
                        + " 进度=\(Int(start))秒原样带过去")
                presentWebAfterPlayer(target)
                return (nil, true)
            }
            guard let request = requestFromPlan(
                plan, provider: provider,
                title: "\(drama.title) · "
                    + chapters[index].episodeLabel,
                start: start, platformId: drama.platform)
            else {
                session.lastError = "模块没有返回可播放地址"
                return (nil, false)
            }
            return (request, false)
        } catch {
            session.lastError = error.localizedDescription
            session.lastLockedEpisode =
                error.lockedEpisodeInfo
            return (nil, false)
        }
    }

    /// 截流切原生后的会话（181）：选集/上下集/
    /// 连播/刷新全保留；原生反复失败 onRefresh
    /// 第 3 次切回网页兜底
    private func makeCapturedSession(
        provider: ModuleProvider, drama: DramaItem,
        chapters: [ChapterItem], startIndex: Int,
        entry: StationHistoryEntry,
        localStream: Bool = false,
        start: Double = 0,
        seedLocalRequest: PlaybackRequest? = nil
    ) -> PlaybackSession {
        let session = StationPlaybackFactory.makeSession(
            provider: provider, drama: drama,
            chapters: chapters, startIndex: startIndex,
            historyStore: historyStore, settings: settings)
        session.index = startIndex
        session.canPrevious = startIndex > 0
        session.canNext = startIndex < chapters.count - 1
        session.episodeLabels = chapters.map(\.episodeLabel)
        let box = CapturedBox()
        // 续播点先进账：流一秒没播出来就全线失败
        // 时 onProgress 不会来，旧版回网页进度归
        // 零。续播那次取流也补进本地流账，失败后
        // 只剩一次重取额度
        box.latestPosition = start
        if let seedLocalRequest {
            box.localTracker.seed(
                seedLocalRequest, index: startIndex)
        }
        let baseProgress = session.onProgress
        let baseImmediate = session.onImmediateProgress
        session.onProgress = { session, position, duration in
            if position > 0 { box.latestPosition = position }
            baseProgress?(session, position, duration)
        }
        session.onImmediateProgress = {
            session, position, duration in
            if position > 0 { box.latestPosition = position }
            baseImmediate?(session, position, duration)
        }
        let switchCaptured: (
            PlaybackSession, Int
        ) async -> PlaybackRequest? = { [self] session, target in
            guard chapters.indices.contains(target)
            else { return nil }
            let oldIndex = session.index
            let oldCanNext = session.canNext
            let oldCanPrevious = session.canPrevious
            session.index = target
            session.canPrevious = target > 0
            session.canNext = target < chapters.count - 1
            let (request, presentedWeb) =
                await resolveCapturedEpisode(
                    provider: provider, drama: drama,
                    chapters: chapters, index: target,
                    start: 0, entry: entry,
                    session: session, box: box)
            if request != nil {
                box.refreshAttempts = 0
                box.webFallbackPresented = false
                // 新集进度从零算，别把上一集的位置
                // 带进新集的回网页续播点
                box.latestPosition = 0
            }
            if request == nil, !presentedWeb {
                session.index = oldIndex
                session.canNext = oldCanNext
                session.canPrevious = oldCanPrevious
            }
            return request
        }
        session.onNext = { session in
            await switchCaptured(session, session.index + 1)
        }
        session.onPrevious = { session in
            await switchCaptured(session, session.index - 1)
        }
        session.onSelectEpisode = { session, index in
            await switchCaptured(session, index)
        }
        session.onRefresh = { [self] session in
            box.refreshAttempts += 1
            // 截流会话前两次留给引擎恢复链第 3 次
            // 回网页；本集已有本地流（续播种子或
            // 选集后取的）则首次刷新即重取流，
            // 失败回网页。只认建会话时的 localStream
            // 会漏掉网页截流进、选集后才走本地流的集
            let localActive = localStream
                || box.localTracker.isActive(
                    index: session.index)
            guard box.refreshAttempts
                    >= (localActive ? 1 : 3),
                  !box.webFallbackPresented
            else { return nil }
            let (request, presentedWeb) =
                await resolveCapturedEpisode(
                    provider: provider, drama: drama,
                    chapters: chapters,
                    index: session.index,
                    start: box.latestPosition,
                    entry: entry, session: session,
                    box: box,
                    feedback: session
                        .consumeRecoveryFeedback())
            if presentedWeb {
                box.webFallbackPresented = true
                DiaryStore.shared.add(
                    "历史原生播放反复失败，切回网页兜底")
            }
            return request
        }
        session.onPrefetchEpisode = nil
        // 播放器线回网页接口接线（181 合并核验，
        // 同详情页）：原生 handler 在时播放页不走
        // onEpisodeWebFallback；失败页回网页钮走
        // onWebFallback。回流地址时重新呈现原生页
        let presentFallback: (
            PlaybackSession, Int, Double, Bool
        ) -> Void = { [self] session, target, start, allowLocal in
            Task { @MainActor in
                let (request, presentedWeb) =
                    await resolveCapturedEpisode(
                        provider: provider, drama: drama,
                        chapters: chapters, index: target,
                        start: start, entry: entry,
                        session: session, box: box,
                        allowLocalStream: allowLocal)
                if presentedWeb { return }
                if let request {
                    // 重新呈现的这集重新起账：进度认
                    // 本次 start（切集为 0、同集为续播
                    // 点），别把上一集位置带进回网页
                    // 续播点；刷新计数也别沿用旧集
                    box.refreshAttempts = 0
                    box.webFallbackPresented = false
                    box.latestPosition = start
                    session.index = target
                    session.canPrevious = target > 0
                    session.canNext =
                        target < chapters.count - 1
                    launch = nil
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + 0.45
                    ) {
                        guard launch == nil else { return }
                        launch = .player(
                            request: request,
                            session: session,
                            resolve: nil)
                    }
                } else {
                    showNotice(session.lastError
                        ?? "回网页播放失败，请重试")
                }
            }
        }
        session.onWebFallback = { session in
            // 失败页「回网页播放」是明确选择：同
            // 集不再试本地流，旧版在这里又取一次
            // 流把人送回刚失败的原生页
            presentFallback(
                session, session.index,
                box.latestPosition, false)
        }
        session.onEpisodeWebFallback = { session, target in
            presentFallback(session, target, 0, true)
        }
        return session
    }

    private func resumeStation(_ rawEntry: StationHistoryEntry) {
        // 续播路由归一（193）：旧 triple 条目
        // 单源已装时走单源详情/播放，不回 triple
        var entry = rawEntry.canonicalized()
        // build262 共用源自适应起播选优（一期）：
        // 当前源在勾选集且同键共用源有原始条目时
        // 比较健康分（取流成功率+速度记账）；异源
        // 明显更优（高15分且本源低于70）才换源
        // 起播，集号/进度走合并最大值续播。未勾选
        // 源永不参与；详情选集属原源、卡顿中途
        // 跨源切备线为二期
        let shared = Set(settings.sharedHistorySources)
        if shared.contains(entry.source) {
            let currentScore = SourceHealthStore.score(
                entry.source)
            if currentScore < 70,
               let best = historyStore
                   .sharedCounterparts(entry)
                   .filter({
                       $0.source != entry.source
                           && moduleStore.provider(
                               for: $0.source) != nil
                           && ($0.totalEpisodes == 0
                               || $0.totalEpisodes
                                   > entry.episodeIndex)
                   })
                   .max(by: {
                       SourceHealthStore.score($0.source)
                           < SourceHealthStore.score($1.source)
                   }) {
                let bestScore = SourceHealthStore.score(
                    best.source)
                if bestScore >= currentScore + 15 {
                    DiaryStore.shared.add(
                        "共用源起播选优：《\(entry.title)》"
                            + "\(entry.source)(健康\(currentScore))"
                            + "→\(best.source)(健康\(bestScore))，"
                            + "进度共用续播")
                    var swapped = best
                    swapped.episodeIndex = entry.episodeIndex
                    swapped.episodeLabel = entry.episodeLabel
                    swapped.position = entry.position
                    swapped.duration = max(
                        entry.duration, best.duration)
                    swapped.totalEpisodes = max(
                        entry.totalEpisodes,
                        best.totalEpisodes)
                    swapped.favorite = entry.favorite
                    entry = swapped
                }
            }
        }
        // 已有续播在途时点别的条目给提示：旧版
        // 静默吞掉，看起来像按钮没反应
        guard resumingStationId == nil else {
            showNotice(resumingStationId == entry.dramaId
                ? "正在打开《\(entry.title)》，请稍候"
                : "正在打开上一部，请稍候")
            return
        }
        guard let provider = moduleStore.provider(for: entry.source) else {
            showNotice("源模块未安装或已停用，无法续播")
            return
        }
        resumingStationId = entry.dramaId
        Task {
            defer { resumingStationId = nil }
            // 继续播放前增量拉（159）：拉完重读条目，
            // 最后观看决定续播集/位置
            await OwnAccountStore.shared.pullIncremental(
                historyStore: historyStore, force: true)
            var entry = entry
            if let fresh = historyStore.entry(
                forDramaId: entry.dramaId) {
                entry = fresh
            }
            guard let detail = try? await provider.detail(
                sourceId: entry.resolvedSourceId
            ), !detail.chapters.isEmpty else {
                showNotice("详情加载失败，请重试")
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
                showNotice("这部剧的详情对不上，已取消续播")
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
            // 网页播放源（爱优腾）续播走官方网页，
            // 不进原生播放页取流报「没有可播放的地
            // 址」（170 真机日记 #430）
            if provider.manifest.hasOffHostPlayback {
                do {
                    let plan = try await provider.resolveMedia(
                        drama: drama, chapter: chapters[index],
                        index: index, total: chapters.count)
                    if plan.lockedInfo != nil {
                        showNotice("该集已锁定")
                        return
                    }
                    guard let ext = plan.external else {
                        showNotice(
                            "源没有返回可打开的播放地址")
                        return
                    }
                    // 211 学红果：续播先 localStream
                    // 本地播，失败回网页线
                    if let local = await LocalStreamPlayback
                        .attempt(
                            provider: provider, ext: ext,
                            drama: drama,
                            chapter: chapters[index],
                            index: index,
                            title: "\(drama.title) · "
                                + chapters[index]
                                    .episodeLabel,
                            start: start) {
                        let session = makeCapturedSession(
                            provider: provider,
                            drama: drama,
                            chapters: chapters,
                            startIndex: index,
                            entry: entry,
                            localStream: true,
                            start: start,
                            seedLocalRequest: local)
                        notice = nil
                        launch = .player(
                            request: local,
                            session: session,
                            resolve: nil)
                        return
                    }
                    guard let target = makeWebTarget(
                        provider: provider, plan: plan,
                        ext: ext, drama: drama,
                        chapters: chapters, index: index,
                        start: start, entry: entry)
                    else {
                        showNotice(
                            "源没有返回可打开的播放地址")
                        return
                    }
                    DiaryStore.shared.add(
                        "历史续播内嵌网页播放：《\(drama.title)》"
                        + "第 \(chapters[index].episodeLabel) 集")
                    notice = nil
                    lastWebTarget = target
                    launch = .web(target)
                } catch {
                    showNotice(error.localizedDescription)
                }
                return
            }
            let session = StationPlaybackFactory.makeSession(
                provider: provider, drama: drama, chapters: chapters,
                startIndex: index, historyStore: historyStore,
                settings: settings
            )
            // 成功打开播放页清旧提示
            notice = nil
            launch = .player(
                request: PlaybackRequest(
                    url: nil,
                    title: "\(drama.title) · "
                        + chapters[index].episodeLabel,
                    startPosition: start,
                    sourceId: provider.manifest.id),
                session: session,
                resolve: {
                    await StationPlaybackFactory
                        .resolveRequest(
                            provider: provider, drama: drama,
                            chapters: chapters,
                            index: index,
                            startPosition: start,
                            session: session)
                })
        }
    }

    private func historyCell(
        _ entry: StationHistoryEntry
    ) -> some View {
        HistoryPosterCell(
            entry: entry,
            sourceName: entry.platform.isEmpty
                ? sourceName(entry.canonicalized().source)
                : sourceName(entry.canonicalized().source)
                    + " · "
                    + platformName(entry.platform),
            resuming: resumingStationId == entry.dramaId,
            onResume: selecting
                ? nil : { resumeStation(entry) },
            selecting: selecting,
            selected: selectedIds.contains(entry.dramaId)
        )
    }

    @ViewBuilder
    private func stationDestination(_ rawEntry: StationHistoryEntry) -> some View {
        let entry = rawEntry.canonicalized()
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
    var selecting: Bool = false
    var selected: Bool = false

    private var progress: Double {
        guard entry.totalEpisodes > 0 else { return 0 }
        let episodeNumber = entry.episodeNumber
        return min(1, Double(episodeNumber) / Double(entry.totalEpisodes))
    }

    private var caption: String {
        let episodeNumber = entry.episodeNumber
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
                // 同首页格（修复轮 31 改 CoverFrame）：2:3
                // 定死 + 图层强制裁切，防横版封面串格；
                // 外层 ZStack 只叠进度条与收藏角标，尺寸
                // 由 CoverFrame 决定（旧外层 aspectRatio 撤）
                CoverFrame(coverURL: entry.coverURL, cornerRadius: 10)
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
            .overlay(alignment: .topLeading) {
                if selecting {
                    Image(systemName: selected
                        ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(selected
                            ? Color.accentColor : .white)
                        .background(.black.opacity(0.35),
                                    in: Circle())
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
                                // 优化轮 ⑱（用户点名）：继续
                                // 播放按钮由播放三角图标改成
                                // 文字「继续播放」胶囊
                                Text("继续播放")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())
                        // 命中区补到 44（胶囊视觉不变，
                        // 透明边距吃点按），防误触进详情
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(2)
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
                // 来源标签是内容层小标签，不用液态玻璃
                // （批次 B：玻璃只留浮层），次级底色即可
                .background(
                    Color.primary.opacity(0.08), in: Capsule()
                )
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        // 整格可点：短标题右侧/标签下方空白旧版
        // 落在 NavigationLink 命中区外，点了没反应
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topLeading)
        .contentShape(Rectangle())
    }
}
