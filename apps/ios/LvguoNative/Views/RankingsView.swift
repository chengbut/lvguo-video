import SwiftUI

/// 榜单页（模块全适配）：当前模块双门控
/// rankingBoards 非空（lvguo 四榜、hgai/ai2048/
/// taiav 三榜）时，首页页头出现「榜单」入口推入
/// 本页；hgai 实测声明三榜，入口会出现、与
/// categories 里的榜单分类并存（保留入口）。榜单切换用与首页分类同款的玻璃胶囊横排
/// （.regular 实体玻璃，选中加白 tint），列表复用
/// 首页网格形态（封面框 + 标题 + 集数，左上角名次
/// 徽标），点条目进既有详情页。数据走数据层的
/// provider.rankingPage(rankingId:page:)，返回与
/// catalogPage 同形的 DramaPage（items/hasMore/
/// warning），分页口径与首页一致：滚近尾部预拉 +
/// 底部「加载更多」兜底。
struct RankingsView: View {
    let provider: ModuleProvider

    @State private var selectedRankingId = ""
    @State private var items: [DramaItem] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorText: String?
    /// 第一页请求代次：连点切榜时旧榜慢响应后到不许
    /// 覆盖新榜条目（与首页 firstPageGeneration 同
    /// 口径，防内容与选中榜单对不上）
    @State private var firstPageGeneration = 0

    /// 双门控榜单表（数据层 rankingBoards：声明
    /// rankings 能力且清单有榜单才非空），不直读
    /// manifest.rankings 绕过能力门控
    private var rankings: [ModuleRanking] {
        provider.rankingBoards
    }

    /// 四态键：驱动状态容器 opacity 过渡动画
    private var contentState: String {
        if rankings.isEmpty { return "none" }
        if loading && items.isEmpty { return "loading" }
        if items.isEmpty && errorText != nil { return "error" }
        if items.isEmpty && !loading { return "empty" }
        return "content"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if rankings.isEmpty {
                    // 入口只在有榜单时出现，这里是兜底：
                    // 模块在页面停留期间被更新/卸载换掉
                    // 清单时不给空白页
                    ContentUnavailableView(
                        "这个模块没有榜单",
                        systemImage: "chart.bar",
                        description: Text("换个站源看看。")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .transition(.opacity)
                } else {
                    rankingChips
                    content
                }
            }
            .padding()
            .animation(GlassAnim.fade, value: contentState)
        }
        .neutralPageBackground()
        .navigationTitle("榜单")
        .navigationBarTitleDisplayMode(.inline)
        // 榜单表变化（模块更新后榜单才到货/换榜）
        // 时重跑补选：选中不在表里就选第一个拉
        // 第一页；返回本页选中仍在表里不重复拉
        .task(id: rankings.map(\.id).joined(separator: ",")) {
            if !rankings.contains(
                where: { $0.id == selectedRankingId }
            ) {
                guard let first = rankings.first else { return }
                selectedRankingId = first.id
                await loadFirstPage()
                return
            }
            // 选中仍在表里但第一页被 .task 取消打断
            // （切走再回来 id 未变、task 重启）：空条目
            // + 无错误 + 没在加载 = 上次没拉完/没拉上，
            // 不重拉就永久卡死在空态，这里补拉第一页
            if items.isEmpty, errorText == nil, !loading {
                await loadFirstPage()
            }
        }
    }

    /// 榜单切换胶囊横排：与首页分类胶囊同形态
    /// （.regular 玻璃、选中白 tint、实体感），榜单
    /// 名不折行；切榜重置条目与页码重拉第一页
    private var rankingChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(rankings) { ranking in
                    Button {
                        // 重点击当前榜单：震动 + 重拉第一
                        // 页，不再静默；加载中只震动
                        guard selectedRankingId != ranking.id
                        else {
                            Haptics.selection()
                            if !loading {
                                Task { await loadFirstPage() }
                            }
                            return
                        }
                        Haptics.selection()
                        withAnimation(GlassAnim.select) {
                            selectedRankingId = ranking.id
                        }
                        Task { await loadFirstPage() }
                    } label: {
                        // 视觉胶囊高 36 不变，命中框扩到
                        // 44（玻璃收进 label 内）
                        Text(ranking.title.isEmpty
                            ? ranking.id : ranking.title)
                            .font(.subheadline.weight(
                                selectedRankingId == ranking.id
                                    ? .semibold : .regular
                            ))
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .glassEffect(
                                selectedRankingId == ranking.id
                                    ? .regular.tint(.white.opacity(0.35))
                                    : .regular,
                                in: Capsule()
                            )
                            .frame(minHeight: 44)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var content: some View {
        if loading && items.isEmpty {
            HomeSkeletonGrid(wide: true, wideColumns: 2)
                .transition(.opacity)
        } else if let errorText, items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("榜单加载失败")
                    .font(.headline)
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.red)
                Button("重试") {
                    Task { await loadFirstPage() }
                }
                .font(.footnote.weight(.medium))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if items.isEmpty && !loading {
            VStack(spacing: 12) {
                ContentUnavailableView(
                    "这个榜单暂时没有内容",
                    systemImage: "chart.bar",
                    description: Text("换个榜单看看。")
                )
                // 第一页空但模块说还有下一页时给继续
                // 拉的入口，不然 hasMore 悬着没处点、
                // 榜单卡死在空状态
                if hasMore {
                    Button {
                        Task { await loadNextPage() }
                    } label: {
                        // 整颗胶囊可点、高 ≥44（对齐搜索页）
                        Group {
                            if loadingMore {
                                ProgressView()
                            } else {
                                Text("加载更多")
                                    .font(.subheadline)
                            }
                        }
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                    }
                    .glassEffect(.regular, in: Capsule())
                    .contentShape(Capsule())
                    .disabled(loadingMore)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            if let errorText {
                // 已有条目时加载更多失败也要看得见、
                // 能重试（与搜索页同口径）
                HStack(spacing: 8) {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                    Spacer()
                    Button("重试") {
                        // hasMore 已假（warning 态）时
                        // loadNextPage 会被 guard 吞掉，
                        // 改重拉第一页
                        Task {
                            if hasMore {
                                await loadNextPage()
                            } else {
                                await loadFirstPage()
                            }
                        }
                    }
                    .font(.footnote.weight(.medium))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
            // build248：横版 16:9 两列，与骨架同形
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12),
                ],
                spacing: 14
            ) {
                // 带下标枚举：名次徽标与分页提前量都
                // 直接用下标（与首页网格同写法）
                ForEach(
                    Array(items.enumerated()), id: \.element.id
                ) { index, item in
                    NavigationLink {
                        DramaDetailView(provider: provider, item: item)
                    } label: {
                        RankingCell(
                            item: item,
                            rank: index + 1,
                            moduleId: provider.manifest.id
                        )
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if hasMore, !loadingMore,
                           index >= items.count - 12 {
                            Task { await loadNextPage() }
                        }
                    }
                }
            }
            if hasMore {
                Button {
                    Task { await loadNextPage() }
                } label: {
                    // 整颗胶囊可点、高 ≥44（对齐搜索页）：
                    // frame/contentShape 进 label，不再
                    // 只有文字那一小块吃点按
                    Group {
                        if loadingMore {
                            ProgressView()
                        } else {
                            Text("加载更多")
                                .font(.subheadline)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Capsule())
                }
                .glassEffect(.regular, in: Capsule())
                .contentShape(Capsule())
                .disabled(loadingMore)
            }
        }
    }

    // MARK: - 数据加载

    /// 拉选中榜单第一页：切榜即重置（条目清空、页码
    /// 回 1），代次守门防旧榜响应覆盖新榜
    @MainActor
    private func loadFirstPage() async {
        let rankingId = selectedRankingId
        guard !rankingId.isEmpty else { return }
        firstPageGeneration += 1
        let generation = firstPageGeneration
        loading = true
        // 切榜清掉上一榜的分页加载态：旧 loadNextPage
        // 的 defer 带代次守门不会误清新榜的，这里先
        // 复位防新榜「加载更多」一直转圈禁用
        loadingMore = false
        // 缓存先行：切回已看榜单秒显，后台刷新替换；
        // 内存缓存未命中再读落盘旧榜（192：冷启动
        // 源冷却/失败时有旧榜兜底，不整页空白）；
        // 都未命中才清旧榜走骨架
        let cacheKey = PageDataCache.rankingKey(
            moduleId: provider.manifest.id, ranking: rankingId
        )
        if let cached = PageDataCache.list(key: cacheKey),
           !cached.items.isEmpty {
            items = cached.items
            hasMore = cached.hasMore
        } else if let stale = PageDataCache.staleList(
            key: cacheKey), !stale.items.isEmpty {
            items = stale.items
            hasMore = stale.hasMore
        } else {
            items = []
            hasMore = false
        }
        page = 1
        errorText = nil
        defer {
            if generation == firstPageGeneration {
                loading = false
            }
        }
        // 冷却期停刷（196）：重试/切回不打源，
        // 显缓存旧榜+剩余秒数
        let cooling = PageDataCache
            .cooldownRemaining(key: cacheKey)
        if cooling > 0 {
            errorText = "源请求冷却中，约\(cooling)秒后"
                + "可刷新（期间显示缓存）"
            DiaryStore.shared.add(
                "榜单冷却期停刷："
                    + "\(provider.manifest.id)/\(rankingId)"
                    + " 剩\(cooling)秒，显缓存不打源")
            return
        }
        do {
            let result = try await provider.rankingPage(
                rankingId: rankingId, page: 1
            )
            guard generation == firstPageGeneration,
                  rankingId == selectedRankingId else { return }
            let fresh = HomeView.deduped(result.items)
            if fresh.isEmpty, !items.isEmpty {
                // 源冷却/失败回空列表+警告（192 日记
                // #490 爱奇艺榜单）：保留缓存旧榜只
                // 摆警告横幅，绝不拿空结果覆盖缓存
                // 整页空白；警告记日记留痕
                if !result.warning.isEmpty {
                    PageDataCache.noteCooldown(
                        key: cacheKey,
                        warning: result.warning)
                    errorText = result.warning
                    DiaryStore.shared.add(
                        "榜单刷新回空保留缓存："
                            + "\(provider.manifest.id)/"
                            + "\(rankingId) "
                            + result.warning)
                }
                return
            }
            items = fresh
            if result.warning.isEmpty {
                PageDataCache.clearCooldown(key: cacheKey)
            }
            hasMore = result.hasMore
            PageDataCache.storeList(
                key: cacheKey, items: items, hasMore: hasMore
            )
            if !result.warning.isEmpty {
                PageDataCache.noteCooldown(
                    key: cacheKey, warning: result.warning)
                errorText = result.warning
                DiaryStore.shared.add(
                    "榜单警告：\(provider.manifest.id)/"
                        + "\(rankingId) " + result.warning)
            }
        } catch {
            guard generation == firstPageGeneration,
                  !HomeView.isCancellation(error) else { return }
            // 有缓存旧榜也摆横幅+记日记（192：旧版
            // 只在空条目时报，失败原因日记查不到）
            errorText = "\(error)"
            DiaryStore.shared.add(
                "榜单加载失败：\(provider.manifest.id)/"
                    + "\(rankingId) \(error)")
        }
    }

    /// 加载下一页：页码递增、条目去重追加；失败保留
    /// 已有条目，错误摆在列表上方供重试（重试仍拉
    /// 同一页，page 只在成功后推进）
    @MainActor
    private func loadNextPage() async {
        let rankingId = selectedRankingId
        guard hasMore, !loadingMore, !loading,
              !rankingId.isEmpty,
              PageDataCache.cooldownRemaining(
                  key: PageDataCache.rankingKey(
                      moduleId: provider.manifest.id,
                      ranking: rankingId)) == 0
        else { return }
        let generation = firstPageGeneration
        loadingMore = true
        defer {
            // 切榜后旧分页收尾不许清新榜的加载态
            if generation == firstPageGeneration {
                loadingMore = false
            }
        }
        do {
            let result = try await provider.rankingPage(
                rankingId: rankingId, page: page + 1
            )
            guard generation == firstPageGeneration,
                  rankingId == selectedRankingId else { return }
            if !result.warning.isEmpty {
                PageDataCache.noteCooldown(
                    key: PageDataCache.rankingKey(
                        moduleId: provider.manifest.id,
                        ranking: rankingId),
                    warning: result.warning)
            }
            page += 1
            items = HomeView.deduped(items + result.items)
            hasMore = result.hasMore
            errorText = result.warning.isEmpty
                ? nil : result.warning
        } catch {
            guard generation == firstPageGeneration,
                  !HomeView.isCancellation(error) else { return }
            errorText = "\(error)"
        }
    }

}

/// 榜单格子：与首页 DramaCell 同形态（封面框 +
/// 两行标题 + 集数），封面左上角叠名次徽标——前三
/// 名橙色实体徽标，其余深色半透明，数字白字保证
/// 在任意封面上可读
private struct RankingCell: View {
    let item: DramaItem
    let rank: Int
    var moduleId: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverFrame(
                coverURL: item.coverURL, cornerRadius: 12,
                aspectRatio: 16.0 / 9.0)
                .coverBlur(source: moduleId, explore: true)
                .overlay(alignment: .topLeading) {
                    Text("\(rank)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            rank <= 3
                                ? Color.orange
                                : Color.black.opacity(0.55),
                            in: Capsule()
                        )
                        .padding(6)
                }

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
