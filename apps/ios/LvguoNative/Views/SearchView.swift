import SwiftUI

/// 搜索页：在当前站源中搜索（对齐 Flutter SearchPage 的形态：
/// 搜索框 + 最近搜索 + 结果网格进详情），走 ModuleProvider.search。
struct SearchView: View {
    @EnvironmentObject private var store: ModuleStore
    @EnvironmentObject private var appearance: AppearanceStore
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var items: [DramaItem] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorText: String?
    /// 加载更多失败就地提示（页脚），不只顶部
    @State private var loadMoreErrorText: String?
    @State private var recents: [String] = []
    /// 模块搜索联想（suggestions 能力）：输入防抖后
    /// 问当前模块要的建议词，点一条直接搜
    @State private var suggestions: [String] = []
    /// 联想请求代次：旧请求结果不许覆盖新输入
    /// （同安卓 suggestionsGeneration 口径）
    @State private var suggestionsGeneration = 0
    /// 搜索请求代次：连搜两词旧响应不许覆盖新词结果
    @State private var searchGeneration = 0
    /// 结果所属源（181 切源串源）：结果网格只
    /// 用产出它的源打开详情；切源即作废旧结果
    /// 并按新源重搜已提交词，不拿旧源条目进
    /// 新源详情、旧响应回来也不许顶回
    @State private var resultSourceId = ""

    private var recentsFile: URL {
        store.dataDirectory.appendingPathComponent("recent-searches.json")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 搜索联想在搜索框正下方（.searchable
                // 抽屉在导航栏，内容区顶部即其下方）；
                // 已提交的词不再联想，改了输入才重新出
                if showsSuggestions {
                    suggestionsSection
                        .transition(
                            .opacity.combined(with: .move(edge: .top))
                        )
                }
                if submittedQuery.isEmpty {
                    recentsSection
                } else if loading && items.isEmpty {
                    HomeSkeletonGrid()
                        .transition(.opacity)
                } else if let errorText, items.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("搜索失败")
                            .font(.headline)
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(.red)
                        Button("重试") {
                            Task { await loadFirst() }
                        }
                        .font(.footnote.weight(.medium))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if items.isEmpty {
                    // 空状态统一（修复轮 15，UI-2）；
                    // 带重试（源偶发空响应时不用重打词）
                    VStack(spacing: 4) {
                        ContentUnavailableView(
                            "没有找到相关内容",
                            systemImage: "magnifyingglass",
                            description: Text("换个关键词试试。")
                        )
                        Button("重试") {
                            Task { await loadFirst() }
                        }
                        .font(.footnote.weight(.medium))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else if let provider = store.provider(
                    for: resultSourceId) ?? store.currentProvider() {
                    if let errorText {
                        // 状态一致（批次 B）：已有结果时
                        // 加载更多失败也要看得见、能重试，
                        // 不再只在空结果时才显示错误
                        HStack(spacing: 8) {
                            Text(errorText)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                            Spacer()
                            Button("重试") {
                                // hasMore 已假（warning 态）
                                // 时 loadMore 会被 guard
                                // 吞掉，改重拉第一页
                                Task {
                                    if hasMore {
                                        await loadMore()
                                    } else {
                                        await loadFirst()
                                    }
                                }
                            }
                            .font(.footnote.weight(.medium))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                    }
                    LazyVGrid(
                        // build265 界面模式真生效：平板/
                        // 电视大布局结果卡放宽，与首页
                        // 网格同口径（旧版只首页认）
                        columns: [GridItem(
                            .adaptive(
                                minimum: appearance
                                    .prefersLargeLayout
                                    ? 148 : 104),
                            spacing: 12)],
                        spacing: 14
                    ) {
                        ForEach(items) { item in
                            NavigationLink {
                                DramaDetailView(provider: provider, item: item)
                            } label: {
                                SearchDramaCell(
                                    item: item, moduleId: provider.manifest.id
                                )
                            }
                            .buttonStyle(.plain)
                            // 预拉下一页：滚近尾部即拉，
                            // 不等点「加载更多」
                            .onAppear {
                                // 尾部 12 条内即预拉（旧 6 条
                                // 提前量太小，滚到底还要等）
                                if hasMore, !loadingMore,
                                   items.suffix(12).contains(
                                       where: { $0.id == item.id }
                                   ) {
                                    Task { await loadMore() }
                                }
                            }
                        }
                    }
                    if hasMore, let loadMoreErrorText,
                       !loadingMore {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(loadMoreErrorText)
                                .font(.footnote)
                                .foregroundStyle(.red)
                            Button("重试") {
                                Task { await loadMore() }
                            }
                            .font(.footnote.weight(.medium))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                    } else if hasMore {
                        Button {
                            Task { await loadMore() }
                        } label: {
                            if loadingMore {
                                ProgressView()
                            } else {
                                Text("加载更多")
                                    .font(.subheadline)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(
                            Color.primary.opacity(0.06), in: Capsule()
                        )
                        .contentShape(Capsule())
                        .disabled(loadingMore)
                    }
                } else {
                    // 有结果但站源已不可用（模块被卸/
                    // 换源）：给文案 + 重试，不留空白页
                    VStack(alignment: .leading, spacing: 8) {
                        Text("当前站源不可用")
                            .font(.headline)
                        Text(store.providerError()
                            ?? "站源模块暂时不可用，换个站源或稍后重试。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("重试") {
                            Task { await loadFirst() }
                        }
                        .font(.footnote.weight(.medium))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
            .animation(GlassAnim.fade, value: showsSuggestions)
        }
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: store.currentModule.map { Text("在 \($0.name) 中搜索") } ?? Text("搜索")
        )
        .onSubmit(of: .search) {
            Task { await submit() }
        }
        // 清除 ×（query 变空）连结果一起清：回到
        // 最近搜索，不留旧词结果顶在空搜索框下
        .onChange(of: query) { _, newQuery in
            if newQuery.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty, !submittedQuery.isEmpty {
                resetSearchResults()
            }
        }
        // 输入变化即重跑联想任务：.task(id:) 自动取消
        // 上一轮（防抖睡眠中直接作废），快速输入不堆
        // 请求；已发出的调用靠代次号拦旧结果
        .task(id: query) {
            await loadSuggestions(for: query)
        }
        .onAppear {
            recents = (AppData.readJSON(recentsFile) as? [Any])?
                .compactMap { $0 as? String } ?? []
        }
        // 切源（181）：旧源结果/联想/在途请求全
        // 作废；已提交词按新源重搜，未提交只清
        // 联想。旧版结果留着、详情却用新源打开
        .onChange(of: store.currentSourceId) { _, _ in
            suggestionsGeneration += 1
            suggestions = []
            guard !submittedQuery.isEmpty else { return }
            searchGeneration += 1
            items = []
            page = 1
            hasMore = false
            errorText = nil
            loadMoreErrorText = nil
            resultSourceId = ""
            Task { await loadFirst() }
        }
    }

    /// 联想是否上屏：有结果、输入非空、且不是刚提交
    /// 搜过的那个词（提交后列表立刻收起，结果区接管）
    private var showsSuggestions: Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !suggestions.isEmpty && !text.isEmpty && text != submittedQuery
    }

    /// 联想列表：点一条直接以该词搜索（同安卓点
    /// chip 直接搜）。行高 44 触控达标，样式与最近
    /// 搜索的浅底胶囊同口径
    private var suggestionsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.offset) { index, text in
                if index > 0 {
                    Divider()
                }
                Button {
                    Haptics.selection()
                    query = text
                    Task { await submit() }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(text)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .background(
            Color.primary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 16)
        )
    }

    /// 拉搜索联想：300ms 防抖后问当前模块。模块未
    /// 声明 suggestions 能力不发请求；调用失败静默
    /// 清空、不报错打扰（联想只是辅助，搜本身不受
    /// 影响）。provider.suggestions(query:) 为数据层
    /// 约定签名，返回建议词数组
    @MainActor
    private func loadSuggestions(for rawQuery: String) async {
        let text = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        suggestionsGeneration += 1
        let generation = suggestionsGeneration
        guard !text.isEmpty, text != submittedQuery,
              let provider = store.currentProvider(),
              provider.manifest.capabilities.contains("suggestions")
        else {
            suggestions = []
            return
        }
        // 联想缓存命中即上屏，不等防抖与网络
        let cacheKey = PageDataCache.suggestionsKey(
            moduleId: provider.manifest.id, query: text
        )
        if let cached = PageDataCache.suggestionWords(key: cacheKey) {
            suggestions = cached
            return
        }
        // 防抖：停手 300ms 才发请求，期间继续输入
        // 本任务被 .task(id:) 取消，睡眠直接抛错作废
        do {
            try await Task.sleep(nanoseconds: 300_000_000)
        } catch {
            return
        }
        guard generation == suggestionsGeneration, !Task.isCancelled
        else { return }
        do {
            let items = try await provider.suggestions(query: text)
            // 旧请求不覆盖新输入：代次变了或输入已改
            // 都丢弃这一批结果
            guard generation == suggestionsGeneration,
                  store.currentSourceId
                      == provider.manifest.id,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == text
            else { return }
            var seen = Set<String>()
            let next = items
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
                .prefix(10)
                .map { $0 }
            PageDataCache.storeSuggestions(key: cacheKey, words: next)
            withAnimation(GlassAnim.fade) {
                suggestions = next
            }
        } catch {
            if generation == suggestionsGeneration {
                suggestions = []
            }
        }
    }

    @ViewBuilder
    private var recentsSection: some View {
        if store.currentModule == nil {
            Text(store.providerError() ?? "还没有可用的站源模块，先去「资源」页安装。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if !recents.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("最近搜索")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("清除") {
                        recents = []
                        AppData.writeJSON([String](), to: recentsFile)
                    }
                    .font(.caption)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                FlowChips(items: recents) { text in
                    query = text
                    Task { await submit() }
                }
            }
        } else {
            Text("输入关键词搜索当前站源的内容")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    /// 清空已提交搜索：结果/错误/分页全复位，
    /// 在途请求靠代次作废（旧响应回来不许把已
    /// 清掉的结果顶回来）
    private func resetSearchResults() {
        searchGeneration += 1
        submittedQuery = ""
        items = []
        page = 1
        hasMore = false
        loading = false
        loadingMore = false
        errorText = nil
        loadMoreErrorText = nil
        suggestions = []
        resultSourceId = ""
    }

    @MainActor
    private func submit() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // 站源不可用也要给文案，不静默吞掉这次提交
        guard store.currentProvider() != nil else {
            submittedQuery = text
            items = []
            hasMore = false
            errorText = store.providerError()
                ?? "当前站源不可用，换个站源或稍后重试。"
            return
        }
        // 提交即收联想并作废在途请求，结果区接管
        suggestionsGeneration += 1
        suggestions = []
        resultSourceId = store.currentSourceId
        submittedQuery = text
        if !recents.contains(text) {
            recents.insert(text, at: 0)
            recents = Array(recents.prefix(20))
            AppData.writeJSON(recents, to: recentsFile)
        }
        await loadFirst()
    }

    @MainActor
    private func loadFirst() async {
        guard let provider = store.currentProvider() else {
            errorText = store.providerError()
                ?? "当前站源不可用，换个站源或稍后重试。"
            return
        }
        searchGeneration += 1
        let generation = searchGeneration
        // 新一轮第一页作废在途分页：先清 loadingMore，
        // 旧 loadMore 的 defer 带代次守门不会误清新轮
        loadingMore = false
        let sourceId = provider.manifest.id
        resultSourceId = sourceId
        let queryText = submittedQuery
        let cacheKey = PageDataCache.searchKey(
            moduleId: provider.manifest.id, query: queryText
        )
        // 缓存先行：同词重搜/返回秒显，后台刷新替换；
        // 未命中清旧结果走骨架，不顶旧词内容
        let cached = PageDataCache.list(key: cacheKey)
        if let cached, !cached.items.isEmpty {
            items = cached.items
            page = 1
            hasMore = cached.hasMore
        } else {
            items = []
            hasMore = false
        }
        loading = true
        errorText = nil
        loadMoreErrorText = nil
        defer { if generation == searchGeneration { loading = false } }
        do {
            let result = try await provider.search(
                page: 1, query: queryText, timeout: 20)
            guard generation == searchGeneration,
                  submittedQuery == queryText,
                  store.currentSourceId == sourceId,
                  resultSourceId == sourceId else { return }
            items = HomeView.deduped(result.items)
            page = 1
            hasMore = result.hasMore
            PageDataCache.storeList(
                key: cacheKey, items: items, hasMore: hasMore
            )
            // 封面只预取首屏窗口，不全量抢带宽
            CoverImageCache.prefetch(
                urls: items.prefix(42).compactMap {
                    CoverURL.make($0.coverURL)
                }
            )
            if !result.warning.isEmpty {
                errorText = result.warning
            }
            // 首屏填满：第一页后串行续拉到 >=18
            // 条或无更多（最多续 6 页防小页源无限
            // 拉），失败即停、页脚留重试
            var extraPages = 0
            while hasMore, items.count < 18,
                  extraPages < 6,
                  generation == searchGeneration,
                  submittedQuery == queryText,
                  store.currentSourceId == sourceId {
                extraPages += 1
                let grew = await loadMore()
                if !grew { break }
            }
        } catch {
            guard generation == searchGeneration else { return }
            if items.isEmpty {
                errorText = error.localizedDescription
                hasMore = false
            }
        }
    }

    @MainActor
    @discardableResult
    private func loadMore() async -> Bool {
        // 分页只续结果所属源（181）：切源后旧
        // 分页不许拿新源续旧结果
        guard resultSourceId == store.currentSourceId,
              let provider = store.provider(
                  for: resultSourceId),
              hasMore, !loadingMore else { return false }
        let sourceId = resultSourceId
        let queryText = submittedQuery
        let generation = searchGeneration
        loadMoreErrorText = nil
        loadingMore = true
        defer {
            // 代次守门：换词/重搜后旧分页收尾不许清
            // 新一轮 loadMore 的加载态
            if generation == searchGeneration {
                loadingMore = false
            }
        }
        do {
            let next = page + 1
            let result = try await provider.search(
                page: next, query: queryText, timeout: 20)
            guard submittedQuery == queryText,
                  generation == searchGeneration,
                  store.currentSourceId == sourceId,
                  resultSourceId == sourceId else { return false }
            // 分页追加按 drama id 去重（与榜单 deduped
            // 同口径）：模块分页重叠时重复 id 进网格
            // 会让 ForEach 身份错乱、点错条目
            items = HomeView.deduped(items + result.items)
            page = next
            hasMore = result.hasMore
            errorText = result.warning.isEmpty ? nil : result.warning
            // 只预取新一页（批次 B）：旧页封面已预取过，
            // 不再每翻一页把全部结果重拉一遍
            CoverImageCache.prefetch(
                urls: result.items.compactMap { CoverURL.make($0.coverURL) }
            )
            return true
        } catch {
            // 已清搜索/已换词时旧失败不许顶回错误条
            guard generation == searchGeneration,
                  submittedQuery == queryText,
                  store.currentSourceId == sourceId else { return false }
            // 页脚就地显错误+重试，不只顶部 errorText
            loadMoreErrorText = error.localizedDescription
            return false
        }
    }
}

/// 简单的流式标签布局（最近搜索）
private struct FlowChips: View {
    let items: [String]
    let onTap: (String) -> Void

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 72), spacing: 8)],
            alignment: .leading,
            spacing: 8
        ) {
            ForEach(items, id: \.self) { item in
                Button(item) { onTap(item) }
                    .font(.footnote)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(
                        Color.primary.opacity(0.06), in: Capsule()
                    )
                    .contentShape(Capsule())
            }
        }
    }
}

/// 搜索结果格子（与首页 DramaCell 同形态）
private struct SearchDramaCell: View {
    let item: DramaItem
    var moduleId: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 同首页格（修复轮 31 改 CoverFrame）：2:3
            // 定死 + 图层强制裁切，防横版封面串格
            CoverFrame(coverURL: item.coverURL, cornerRadius: 14)
                .coverBlur(source: moduleId, explore: true)
            Text(item.title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if item.totalEpisodes > 0 {
                Text("共 \(item.totalEpisodes) 集")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
