import SwiftUI

/// 详情页：模块 detail() 拉剧目信息与集数列表，
/// 点集 → resolveMedia() 拿播放计划 → PlayerPage 播放（headers 沿用一期注入）。
/// 播放进度写站源历史（可续播），播完按设置自动连播下一集；
/// 「下载」模式下点集改为入队下载（走 resolveMedia 取址）。

/// 一次播放启动的全部入参（修复轮 34）：请求 + 会话 +
/// 页内取址闭包打包成一个 Identifiable 值，详情页用它
/// 单值驱动 fullScreenCover(item:)——替代旧版四个状态
/// 分开写 + 封面内容 if let 读 playRequest 的写法：
/// 呈现与状态写入赛跑时封面可能拿到空内容（白屏且
/// 播放页永不创建）；单值写入后内容永远非空，每次
/// 点播都是新 id，呈现异常也不会卡死在旧状态上
private struct PlayerLaunch: Identifiable {
    let id = UUID()
    let request: PlaybackRequest
    let session: PlaybackSession
    let initialResolve: (() async -> PlaybackRequest?)?
}

struct DramaDetailView: View {
    let provider: ModuleProvider
    let item: DramaItem

    @EnvironmentObject private var historyStore: HistoryStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var downloadPreferences:
        DownloadPreferencesStore

    @State private var drama: DramaItem?
    @State private var chapters: [ChapterItem] = []
    @State private var loading = true
    @State private var errorText: String?
    @State private var message: String?
    @State private var resolvingIndex: Int?
    /// 播放启动值（修复轮 34）：play() 打包好一次写
    /// 入，封面按 item 呈现；延迟首播取址（修复轮
    /// 26）装在启动值里，取址由播放页在页内执行
    @State private var playerLaunch: PlayerLaunch?
    /// 入口预热去重（2.2.3）：已预热的首集键（条目
    /// id|集下标），同键只热一次；切季换条目后键变
    /// 化，会对新首集再热一次
    @State private var warmedStartKey: String?
    @State private var downloadMode = false
    @State private var selectedGroup = 0
    @State private var errorExpanded = false
    /// 多季合并（修复轮 30）：在详情页内切季时替换的
    /// 当前条目；nil = 用打开本页时传入的 item
    @State private var currentItem: DramaItem?
    /// 同系列各季（按季号排序，含当前季）；不足两季
    /// 时为空，选季行不出现
    @State private var seasons: [(season: Int, label: String, entry: DramaItem)] = []
    @State private var seasonLookupDone = false
    /// 详情请求代次：切季连点时旧季 detail 后到不许
    /// 覆盖新季选集（旧版无守门，慢响应回来页面顶着
    /// 新季标题播旧季集数）
    @State private var detailGeneration = 0
    /// 模块 coverAddress 解析出的封面地址（声明 cover
    /// 能力的模块）：异步取、取到才换，取不到/失败
    /// 一律回退条目内联 cover，不阻塞首屏
    @State private var resolvedCoverURL: String?

    /// 本页当前条目（切季后为所选季的条目）
    private var activeItem: DramaItem { currentItem ?? item }

    /// 本系列的归一化系列名（选季第一季兜底，2.3.6）：
    /// 当前条目有季标记时用解析出的 base；无标记时
    /// 当前标题本身就是系列名。空则无兜底。
    private var seriesBase: String? {
        if let parsed = SeriesSeason.parse(activeItem.title) {
            return parsed.base
        }
        let base = SeriesSeason.normalizeBase(activeItem.title)
        return base.isEmpty ? nil : base
    }

    /// 头部展示的剧目：detail() 的结果优先，但封面/标题/总集数/
    /// 简介在 detail 里为空时回落到列表页传进来的 item——
    /// Flutter 版头部一直用传入的剧目、只从 detail 取选集；
    /// 旧版整体替换会把已有的封面弄丢（真机首测实证）。
    private var displayDrama: DramaItem {
        guard var merged = drama else { return activeItem }
        if merged.coverURL.isEmpty { merged.coverURL = activeItem.coverURL }
        if merged.title.isEmpty { merged.title = activeItem.title }
        if merged.totalEpisodes <= 0 { merged.totalEpisodes = activeItem.totalEpisodes }
        if merged.desc.isEmpty { merged.desc = activeItem.desc }
        if merged.sourceId.isEmpty { merged.sourceId = activeItem.sourceId }
        return merged
    }

    /// 问模块要封面地址（cover 能力，数据层
    /// provider.coverAddress）：未声明能力直接回退
    /// 内联 cover；调用失败/返回空同样回退，不报错
    /// 不阻塞——封面是锦上添花，详情主链优先。切季
    /// 时 task id 变化会取消旧任务，先清旧地址防新
    /// 季顶着旧季封面
    private func resolveCoverAddress() async {
        resolvedCoverURL = nil
        guard provider.supportsCover else { return }
        let drama = displayDrama
        if let address = try? await provider.coverAddress(
            drama: drama
        ), !address.isEmpty,
           !Task.isCancelled {
            resolvedCoverURL = address
        }
    }

    private var historyEntry: StationHistoryEntry? {
        historyStore.entry(forDramaId: displayDrama.id)
    }

    /// 是否已收藏（修复轮 27）
    private var isFavorite: Bool {
        historyEntry?.favorite ?? false
    }

    private func toggleFavorite() {
        let drama = displayDrama
        if let entry = historyStore.entry(forDramaId: drama.id) {
            historyStore.setFavorite(
                dramaId: entry.dramaId, favorite: !entry.favorite
            )
        } else {
            var entry = StationHistoryEntry()
            entry.dramaId = drama.id
            entry.source = provider.manifest.id
            entry.sourceId = drama.sourceId
            entry.title = drama.title
            entry.coverURL = drama.coverURL
            entry.totalEpisodes = drama.totalEpisodes
            entry.normalizeSourceId()
            historyStore.favoriteEntry(entry)
        }
    }

    var body: some View {
        // displayDrama 只算一次往下传：旧版 header 内
        // 每处引用都重算合并、navigationTitle 再算一
        // 遍，body 每次重算付十来次结构体合并
        let drama = displayDrama
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(drama: drama)
                if seasons.count >= 2 {
                    seasonPicker
                }
                if let errorText {
                    errorNotice(errorText)
                }
                if let message {
                    notice(message, isError: false)
                }
                if loading && chapters.isEmpty {
                    ProgressView("正在加载详情…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                        .transition(.opacity)
                } else {
                    episodeList
                        .id(activeItem.id)
                        .transition(.opacity)
                }
            }
            .padding()
            .animation(
                GlassAnim.fade,
                value: loading && chapters.isEmpty
            )
            .animation(GlassAnim.fade, value: activeItem.id)
        }
        .navigationTitle(drama.title)
        .navigationBarTitleDisplayMode(.inline)
        // 全屏 push（对齐 Flutter：详情页在壳外全屏呈现）：
        // 隐藏底部 tab bar，否则详情页底部胶囊会与 tab bar
        // 双层叠加（真机 1.2 截图实证）
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom) {
            if !chapters.isEmpty {
                bottomCapsule
            }
        }
        .task { await loadDetail() }
        // 封面分档（cover 能力）：进页异步问模块要封
        // 面地址（ai2048 走 image/proxy 解密图、taiav
        // 补全相对地址），显示框 100×150，加载器按
        // 512 像素降采样不拉原图；切季换条目时 id 变
        // 化自动重取，旧结果先清防串封面
        .task(id: activeItem.id + "|" + activeItem.sourceId) {
            await resolveCoverAddress()
        }
        // 切季换条目瞬间先清旧季封面地址：task(id:)
        // 在新条目渲染后才跑，只靠它清会顶着旧季
        // 封面闪一帧
        .onChange(of: activeItem.id + "|" + activeItem.sourceId) {
            resolvedCoverURL = nil
        }
        .onChange(of: errorText) { _, _ in errorExpanded = false }
        .fullScreenCover(item: $playerLaunch) { launch in
            PlayerPage(
                request: launch.request, session: launch.session,
                initialResolve: launch.initialResolve
            )
        }
    }

    private func notice(_ text: String, isError: Bool) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(isError ? .red : .secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .glassEffect(
                // 修复轮 27：成功提示底色改跟随主题色
                // （旧版写死绿，不跟「外观 → 主题色」）
                .regular.tint(isError ? .red.opacity(0.08)
                    : appearance.themeColor.seed.opacity(0.08)),
                in: RoundedRectangle(cornerRadius: 16)
            )
    }

    /// 错误卡（修复轮 3 改可折叠）：模块取流失败会把整条
    /// 尝试链拼成一段长文（签名/App/网页/官网各路径），默认
    /// 只显示首个失败原因，点「展开全文」看完整原文——展开
    /// 后是原文一字不删，透出原则不变。
    private func errorNotice(_ text: String) -> some View {
        let summary = Self.errorSummary(text)
        let collapsible = summary != text
        return VStack(alignment: .leading, spacing: 8) {
            Text(errorExpanded || !collapsible ? text : summary)
                .font(.footnote)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
            if collapsible {
                Button {
                    errorExpanded.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text(errorExpanded ? "收起" : "展开全文")
                        Image(systemName: errorExpanded ? "chevron.up" : "chevron.down")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red.opacity(0.8))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassEffect(
            .regular.tint(.red.opacity(0.08)),
            in: RoundedRectangle(cornerRadius: 16)
        )
    }

    /// 摘要 = 首个失败原因：优先第一行；单行长文取第一个
    /// 「；」之前的段落（模块错误链正是以「；」拼接各路径）；
    /// 段落仍过长时截到 90 字（仅折叠态的显示截断，展开
    /// 全文不受影响）。
    static func errorSummary(_ text: String) -> String {
        let firstLine = text.split(separator: "\n", omittingEmptySubsequences: false)
            .first.map(String.init) ?? text
        var summary = firstLine
        if summary.count > 90,
           let cut = summary.firstIndex(of: "；"),
           cut != summary.startIndex {
            summary = String(summary[..<cut])
        }
        if summary.count > 90 {
            summary = String(summary.prefix(90)) + "…"
        }
        return summary
    }

    private func header(drama displayDrama: DramaItem) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(.quaternary)
                // 模块 coverAddress 解析到的地址优先，
                // 没有就用条目内联 cover（回退口径）
                let coverText = resolvedCoverURL
                    ?? displayDrama.coverURL
                if coverText.isEmpty {
                    Image(systemName: "play.rectangle.on.rectangle")
                        .foregroundStyle(.secondary)
                } else {
                    // 自建封面加载器（修复轮 15，F1）：
                    // 内存/磁盘缓存 + 按显示尺寸降采样
                    CoverImageView(url: URL(string: coverText))
                }
            }
            .frame(width: 100, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .coverBlur(source: provider.manifest.id, explore: false)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Text(displayDrama.title)
                        .font(.headline)
                    Spacer(minLength: 0)
                    // 收藏星标（修复轮 27）：点亮进历史页
                    // 的收藏；还没看过也能先收藏（建一条
                    // 无进度的历史条目承载标记）
                    Button {
                        toggleFavorite()
                    } label: {
                        Image(systemName: isFavorite
                            ? "star.fill" : "star")
                            .font(.body)
                            .foregroundStyle(isFavorite
                                ? appearance.themeColor.seed : .secondary)
                    }
                    .buttonStyle(.plain)
                }
                if displayDrama.totalEpisodes > 0 {
                    Text("共 \(displayDrama.totalEpisodes) 集")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // 付费信息标识：选集里有 VIP/付费集时
                // 头部一并标明集数（只标识不绕过）
                let paidCount = chapters.filter { !$0.paidBadge.isEmpty }.count
                if paidCount > 0 {
                    let hasVIP = chapters.contains { $0.paidBadge == "VIP" }
                    Text(hasVIP ? "含 VIP 集 \(paidCount) 集" : "含付费集 \(paidCount) 集")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .glassEffect(
                            .regular.tint(.orange.opacity(0.4)),
                            in: Capsule()
                        )
                }
                if !displayDrama.desc.isEmpty {
                    Text(displayDrama.desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(5)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        // 修复轮 27：头部卡底色改跟随主题色（旧版写死绿）
        .glassEffect(
            .regular.tint(appearance.themeColor.seed.opacity(0.08)),
            in: RoundedRectangle(cornerRadius: 20)
        )
    }

    /// 选季行（修复轮 30）：同系列各季合成一页，点任
    /// 意一季在本页内换季（重拉该季详情与选集），不
    /// 用退回列表再找。当前季按条目 id 对号高亮
    private var seasonPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("选季")
                .font(.subheadline.weight(.semibold))
            ScrollView(.horizontal, showsIndicators: false) {
                // 季数多时懒加载横排，只建可见胶囊
                LazyHStack(spacing: 8) {
                    ForEach(seasons, id: \.season) { entry in
                        Button {
                            switchSeason(entry)
                        } label: {
                            Text(entry.label)
                                .font(.footnote.weight(
                                    entry.entry.id == activeItem.id
                                        ? .semibold : .regular
                                ))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            entry.entry.id == activeItem.id
                                ? .regular.tint(.white.opacity(0.35))
                                : .regular,
                            in: Capsule()
                        )
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    /// 切季：换当前条目、清掉上一季的详情与选集状态，
    /// 重新走 loadDetail（选季列表已查到，不重查）
    private func switchSeason(
        _ target: (season: Int, label: String, entry: DramaItem)
    ) {
        guard target.entry.id != activeItem.id else { return }
        withAnimation(GlassAnim.select) {
            currentItem = target.entry
            drama = nil
            chapters = []
            selectedGroup = 0
            errorText = nil
            message = nil
            resolvingIndex = nil
        }
        Task { await loadDetail() }
    }

    /// seasons() 结果建菜单（选季约定，2.3.5）：每项用扁
    /// 平字段直建条目（完整 drama 为底，扁平 id/sourceId/
    /// title/cover/totalEpisode 覆盖），季号/标签从
    /// remark/title 解析；同季多条时首条赢、与当前条目
    /// 同 id 的那条可替换；当前季不在列表里时补当前条
    /// 目兜底。返回按季号排好的全部可用季（调用方数够
    /// 两季才显示）
    private func buildSeasons(
        from items: [[String: Any]]
    ) -> [(season: Int, label: String, entry: DramaItem)] {
        var found: [Int: (season: Int, label: String, entry: DramaItem)] = [:]
        for item in items {
            guard let (season, label, entry) = seasonEntry(from: item)
            else { continue }
            if found[season] == nil || entry.id == activeItem.id {
                found[season] = (season, label, entry)
            }
        }
        // 当前季兜底：模块列表没含当前季时补当前条目，
        // 菜单里当前季才能对号高亮
        if let parsed = SeriesSeason.parse(activeItem.title) {
            if found[parsed.season] == nil {
                found[parsed.season] = (
                    parsed.season, parsed.label, activeItem
                )
            }
        } else if seriesBase != nil, found[1] == nil {
            // 当前条目无季标记：剧名即系列名，它本身
            // 就是第一季（2.3.6），补进菜单
            found[1] = (1, "第 1 季", activeItem)
        }
        return found.values.sorted { $0.season < $1.season }
    }

    /// 单条 seasons() 结果 → 菜单项：季号/标签从 remark/
    /// title 解析（remark 只有标记本身时用 seasonNumber），
    /// 条目用扁平字段覆盖完整 drama；id 与 sourceId 都拿
    /// 不到时丢弃（切季要靠 sourceId 拉详情）
    private func seasonEntry(
        from item: [String: Any]
    ) -> (season: Int, label: String, entry: DramaItem)? {
        let title = JSON.dictString(item["title"])
        let remark = JSON.dictString(item["remark"])
        let season: Int
        let label: String
        if let parsed = SeriesSeason.parse(title) {
            season = parsed.season
            label = parsed.label
        } else if let number = SeriesSeason.seasonNumber(from: remark) {
            season = number
            label = "第 \(number) 季"
        } else if let number = SeriesSeason.seasonNumber(from: title) {
            season = number
            label = "第 \(number) 季"
        } else if let base = seriesBase,
                  SeriesSeason.isFirstSeasonTitle(title, base: base) {
            // 无标记但剧名就是系列名：这就是第一季
            // （第一季常只写剧名，第二季起才标号）
            season = 1
            label = "第 1 季"
        } else {
            return nil
        }
        var merged = (item["drama"] as? [String: Any]) ?? [:]
        for key in ["id", "dramaId", "sourceId", "title", "cover", "totalEpisode"] {
            if let value = item[key], !(value is NSNull) {
                merged[key] = value
            }
        }
        var entry = DramaItem.parse(merged, fallbackSource: provider.manifest.id)
        // dramaId 是「模块id:源内id」复合键：sourceId 为空
        // 时从它拆源内 id；id 为空时直接用 dramaId
        let dramaId = JSON.dictString(item["dramaId"])
        if entry.sourceId.isEmpty, !dramaId.isEmpty {
            if let cut = dramaId.lastIndex(of: ":") {
                let tail = String(dramaId[dramaId.index(after: cut)...])
                if !tail.isEmpty { entry.sourceId = tail }
            }
        }
        if entry.id.isEmpty, !dramaId.isEmpty { entry.id = dramaId }
        guard !entry.sourceId.isEmpty else { return nil }
        if entry.id.isEmpty {
            entry.id = "\(entry.source):\(entry.sourceId)"
        }
        return (season, label, entry)
    }

    /// 同系列各季查找（修复轮 30；轮 31 改多路）：当
    /// 前标题能解析出季标记才查。命中判定 = 系列名
    /// 一致，或系列头一致（各季副标题常不同，只靠全
    /// 名互相搜不到——2.1.0 真机《全球死考》第七季没
    /// 出选季行的根源）；查询两路：系列全名 2 页 +
    /// 系列头 4 页。同季多条时优先与当前条目同 id
    /// 的那条。不足两季不显示选季行。失败静默，但结
    /// 果（含扫描数与命中数）记日记，下次不出选季行
    /// 时凭日记就能定位卡在哪一环
    @MainActor
    private func lookupSeasons() async {
        // 选季约定（2.3.5）：优先调模块 seasons()，扁
        // 平字段直建菜单；不可用/报错/返回空时回退下
        // 述标题搜索。空数组本身不是错误（短剧多数无
        // 系列剧），回退后仍不足两季才不显示选季行
        if provider.manifest.capabilities.contains("seasons") {
            let fetched = await provider.fetchSeasons(
                sourceId: activeItem.sourceId
            )
            if let items = fetched {
                let built = buildSeasons(from: items)
                if built.count >= 2 {
                    seasons = built
                    DiaryStore.shared.add(
                        "选季：模块 seasons() 取回 \(items.count) 项，建菜单 \(built.count) 季"
                    )
                    return
                }
                DiaryStore.shared.add(
                    "选季：模块 seasons() 取回 \(items.count) 项、可用 \(built.count) 季，回退标题搜索"
                )
            } else {
                DiaryStore.shared.add(
                    "选季：模块 seasons() 调用失败，回退标题搜索"
                )
            }
        }
        // 当前季（修复 2.3.6）：有标记按标记；无标记时
        // 当前条目本身就是第一季（剧名即系列名），用
        // 它当查询词找其他季——以前无标记直接 return，
        // 查找根本不启动，第一季永不出现。
        // 开头留痕（修复轮 32）：跑没跑、卡哪一环都有据
        let parsed: SeriesSeason
        let baseQuery: String
        if let p = SeriesSeason.parse(activeItem.title) {
            parsed = p
            // 解析成功但查询词为空（标题只剩标记本身，
            // 如只有「S1」）时也留痕，别静默 return
            // （修复轮 35）
            guard let q = SeriesSeason.searchQuery(for: activeItem.title)
            else {
                DiaryStore.shared.add(
                    "选季查找：解析为第 \(p.season) 季但查询词为空，不查"
                )
                return
            }
            baseQuery = q
            DiaryStore.shared.add(
                "选季查找开始：《\(activeItem.title)》解析为第 \(p.season) 季"
            )
        } else if let base = seriesBase {
            parsed = SeriesSeason.firstSeason(base: base)
            let q = activeItem.title.trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else {
                DiaryStore.shared.add("选季查找：标题为空，不查")
                return
            }
            baseQuery = q
            DiaryStore.shared.add(
                "选季查找开始：《\(activeItem.title)》无季标记，按第一季查"
            )
        } else {
            DiaryStore.shared.add(
                "选季查找开始：《\(activeItem.title)》标题无季标记，不查"
            )
            return
        }
        var found: [Int: (season: Int, label: String, entry: DramaItem)] = [:]
        found[parsed.season] = (parsed.season, parsed.label, activeItem)
        var queries: [(query: String, maxPage: Int)] = [(baseQuery, 2)]
        // 全标题原样再搜一路（修复轮 33）：有的模块搜索
        // 只认完整标题，去标记后的查询反而搜不到东西
        let fullTitle = activeItem.title.trimmingCharacters(
            in: .whitespaces
        )
        if fullTitle != baseQuery {
            queries.append((fullTitle, 2))
        }
        if let head = SeriesSeason.headQuery(for: activeItem.title)
            ?? SeriesSeason.headPart(of: baseQuery),
           head != baseQuery, head != fullTitle {
            queries.append((head, 4))
        }
        // 当前条系列头只算一次：旧版逐候选 sameHead
        // 把两侧标题的解析+切头全重跑一遍，扫几百条
        // 候选就是几百次重复解析
        let activeHead = SeriesSeason.headQuery(for: activeItem.title)
            .map { SeriesSeason.normalizeBase($0) }
        var scanned = 0
        for plan in queries {
          for attempt in 0..<3 {
            do {
                var page = 1
                var hasMore = true
                while hasMore, page <= plan.maxPage {
                    let result = try await provider.search(
                        page: page, query: plan.query
                    )
                    scanned += result.items.count
                    for candidate in result.items {
                        // 季号/标签/系列名（修复 2.3.6）：有标记
                        // 按标记；无标记但归一化标题与系列名
                        // 一致时算第一季——以前 parse 不出就
                        // continue，第一季永不出现。
                        let hitSeason: Int
                        let hitLabel: String
                        let hitBase: String
                        if let hit = SeriesSeason.parse(candidate.title) {
                            hitSeason = hit.season
                            hitLabel = hit.label
                            hitBase = hit.base
                        } else if SeriesSeason.isFirstSeasonTitle(
                            candidate.title, base: parsed.base
                        ) {
                            hitSeason = 1
                            hitLabel = "第 1 季"
                            hitBase = parsed.base
                        } else {
                            continue
                        }
                        let sameHead = (activeHead.map { $0.count >= 2 }
                            ?? false)
                            && SeriesSeason.headQuery(
                                for: candidate.title
                            ).map {
                                SeriesSeason.normalizeBase($0)
                            } == activeHead
                        let sameSeries = hitBase == parsed.base || sameHead
                        guard sameSeries else { continue }
                        if let existing = found[hitSeason] {
                            if candidate.id == activeItem.id {
                                found[hitSeason] = (
                                    hitSeason, hitLabel, candidate
                                )
                            } else if existing.entry.id != activeItem.id,
                                      candidate.sourceId
                                        == existing.entry.sourceId {
                                continue
                            }
                        } else {
                            found[hitSeason] = (
                                hitSeason, hitLabel, candidate
                            )
                        }
                    }
                    hasMore = result.hasMore
                    page += 1
                }
                break
            } catch {
                DiaryStore.shared.add(
                    "选季查找失败（第 \(attempt + 1) 次）：\(error.localizedDescription)"
                )
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
          }
        }
        DiaryStore.shared.add(
            "选季查找：《\(activeItem.title)》扫 \(scanned) 条、命中 \(found.count) 季"
        )
        let sorted = found.values.sorted { $0.season < $1.season }
        if sorted.count >= 2 {
            seasons = sorted
        } else {
            // 不足两季不显示选季行：单独留痕，下次不出
            // 选季行时一眼就能分清是「没查到」还是「只
            // 有一季」（修复轮 35；扫/命中数见上一条）
            DiaryStore.shared.add(
                "选季不足两季（命中 \(sorted.count) 季），不显示选季行"
            )
        }
    }

    /// 续播目标集下标：按历史里的集号在最新选集里匹配
    /// （HistoryResume，与 Flutter resumeEpisodeIndex 一致）；
    /// 没有历史时从第一集开始。
    private var resumeIndex: Int? {
        guard !chapters.isEmpty else { return nil }
        guard let entry = historyEntry else { return 0 }
        let episodeNumber = entry.episodeNumber
        return HistoryResume.chapterIndex(
            chapters: chapters, episodeNumber: episodeNumber, finished: entry.finished
        )
    }

    /// 底部悬浮胶囊，照搬 Flutter 详情页：左「下载选集」开关，
    /// 右主按钮（继续播放 / 重播 / 播放 · 第 N 集）。
    /// 双胶囊外包 GlassEffectContainer 成组（修复轮 15，
    /// G2）：相邻玻璃统一采样、边缘融合，不再各自为政；
    /// 容器内不再嵌套玻璃，胶囊保留各自 glassEffect
    private var bottomCapsule: some View {
        GlassEffectContainer(spacing: 8) {
            bottomCapsuleContent
        }
    }

    private var bottomCapsuleContent: some View {
        // 续播下标与标题只算一次：旧版按钮动作、标题
        // 各算一遍 resumeIndex（历史查找 + 选集扫描）
        let resume = resumeIndex
        let playTitle = mainPlayTitle(resumeIndex: resume)
        return HStack(spacing: 10) {
            Button {
                downloadMode.toggle()
                message = downloadMode ? "下载模式：点一集就下载这一集" : nil
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: downloadMode ? "checkmark" : "arrow.down.circle")
                    Text(downloadMode ? "完成" : "下载选集")
                        .font(.subheadline.weight(.medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular, in: Capsule())

            Button {
                guard let index = resume else { return }
                play(chapter: chapters[index], index: index)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                    Text(playTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
            }
            .buttonStyle(.plain)
            // 修复轮 27：继续播放按钮改跟随主题色（旧版写死绿）
            .glassEffect(
                .regular.tint(appearance.themeColor.seed.opacity(0.30)),
                in: Capsule()
            )
            .disabled(resolvingIndex != nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func mainPlayTitle(resumeIndex: Int?) -> String {
        guard let index = resumeIndex else { return "播放" }
        let label = chapters[index].episodeLabel
        guard let entry = historyEntry else {
            return "播放 · 第 \(label) 集"
        }
        if entry.finished {
            return "重播 · 第 \(label) 集"
        }
        return "继续播放 · 第 \(label) 集"
    }

    /// 每组集数（对齐 Flutter episodeGroupSize = 30）
    private static let groupSize = 30

    private var groupCount: Int {
        (chapters.count + Self.groupSize - 1) / Self.groupSize
    }

    private func groupLabel(_ group: Int) -> String {
        let start = group * Self.groupSize
        let end = min(chapters.count, start + Self.groupSize) - 1
        guard chapters.indices.contains(start), chapters.indices.contains(end) else {
            return ""
        }
        let first = chapters[start].episodeLabel
        let last = chapters[end].episodeLabel
        return first == last ? first : "\(first)-\(last)"
    }

    private var episodeList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(downloadMode ? "点选要下载的集数（\(chapters.count)）" : "选集（\(chapters.count)）")
                .font(.subheadline.weight(.semibold))
            if groupCount > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(0..<groupCount, id: \.self) { group in
                            Button {
                                selectedGroup = group
                            } label: {
                                Text(groupLabel(group))
                                    .font(.footnote.weight(
                                        selectedGroup == group ? .semibold : .regular
                                    ))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(
                                selectedGroup == group
                                    ? .regular.tint(.white.opacity(0.35))
                                    : .regular,
                                in: Capsule()
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            let start = min(selectedGroup, max(0, groupCount - 1)) * Self.groupSize
            let end = min(chapters.count, start + Self.groupSize)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 76), spacing: 10)],
                spacing: 10
            ) {
                ForEach(Array(chapters[start..<end].enumerated()), id: \.offset) { offset, chapter in
                    let index = start + offset
                    Button {
                        if downloadMode {
                            Task { await enqueueDownload(chapter: chapter, index: index) }
                        } else {
                            play(chapter: chapter, index: index)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if resolvingIndex == index {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            if downloadMode {
                                Image(systemName: "arrow.down")
                                    .font(.caption2)
                            }
                            Text(chapter.episodeLabel)
                                .font(.footnote)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
                    // VIP/付费徽标挂右上角小标，不遮集号
                    // （只标识不绕过，点集行为不变）
                    .overlay(alignment: .topTrailing) {
                        if !chapter.paidBadge.isEmpty {
                            Text(chapter.paidBadge)
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .glassEffect(
                                    .regular.tint(.orange.opacity(0.45)),
                                    in: Capsule()
                                )
                                .padding(4)
                                .allowsHitTesting(false)
                        }
                    }
                    .disabled(resolvingIndex != nil)
                }
            }
            if chapters.isEmpty && !loading {
                Text("模块没有返回集数")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 数据

    private func loadDetail() async {
        detailGeneration += 1
        let generation = detailGeneration
        let target = activeItem
        loading = true
        defer {
            if generation == detailGeneration { loading = false }
        }
        do {
            let result = try await provider.detail(sourceId: target.sourceId)
            // 已切到别的季：旧季详情丢弃，不覆盖新季
            guard generation == detailGeneration else { return }
            drama = result.drama
            chapters = result.chapters
            // 默认停在续播集所在的那一组（Flutter 同）
            if let index = resumeIndex {
                selectedGroup = index / Self.groupSize
            }
        } catch {
            guard generation == detailGeneration else { return }
            errorText = error.localizedDescription
        }
        // 入口预热（2.2.3）：首集一确定就后台取址
        // 预热，赶在用户点开之前把冷起成本花掉
        warmStartEpisode()
        // 多季查找只做一次（修复轮 30）：切季复用结果
        if !seasonLookupDone {
            seasonLookupDone = true
            // 独立任务：详情页 .task 随点播/离页取消时选季不陪葬
            // （CancellationError 静默失败、永不重试的根源）
            Task { await lookupSeasons() }
        }
    }

    /// 入口预热（2.2.3）：详情加载完、首集（续播目
    /// 标集）一确定，立刻在后台把这一集取址并预
    /// 热——变体门控先探完、整条流预下到本地，用
    /// 户点开时不再冷起（播放页内的下一集预热管
    /// 不到「点开第一集」）。失败静默：点开时走正
    /// 常取址链兜底。同一首集只热一次（页级键去
    /// 重）；切季换条目后键变化，对新首集再热一次
    private func warmStartEpisode() {
        guard let index = resumeIndex,
              chapters.indices.contains(index) else { return }
        let key = "\(activeItem.id)|\(index)"
        guard warmedStartKey != key else { return }
        warmedStartKey = key
        let chapter = chapters[index]
        let total = chapters.count
        Task {
            do {
                let plan = try await provider.resolveMedia(
                    drama: displayDrama,
                    chapter: chapter,
                    index: index,
                    total: total
                )
                guard let request = requestFromPlan(
                    plan,
                    title: "\(displayDrama.title) · \(chapter.episodeLabel)",
                    start: 0
                ) else { return }
                PlaybackEngine.warmVariantGate(for: request)
                LocalFileServer.shared.warmProxyFull(for: request)
                DiaryStore.shared.add(
                    "入口预热：《\(displayDrama.title)》"
                        + "第 \(chapter.episodeLabel) 集已取址，"
                        + "门控与整流预下已在后台进行"
                )
            } catch {
                // 静默：点开时正常取址兜底
            }
        }
    }

    private func makeEntry(index: Int, position: Double, duration: Double) -> StationHistoryEntry {
        var entry = StationHistoryEntry()
        entry.dramaId = displayDrama.id
        entry.source = displayDrama.source.isEmpty ? provider.manifest.id : displayDrama.source
        entry.sourceId = displayDrama.sourceId
        entry.title = displayDrama.title
        entry.coverURL = displayDrama.coverURL
        entry.totalEpisodes = displayDrama.totalEpisodes
        entry.episodeIndex = index
        entry.episodeLabel = chapters.indices.contains(index)
            ? chapters[index].episodeLabel : "\(index + 1)"
        entry.position = position
        entry.duration = duration
        entry.updatedAt = Date()
        entry.normalizeSourceId()
        return entry
    }

    /// 组装一次播放会话：进度回调写历史，上下集/选集 handler
    /// 自行推进 session.index 并重新取址；取址失败把原始错误
    /// 写进 session.lastError，播放页会原样透出（不再静默吞掉）。
    private func makeSession(startIndex: Int) -> PlaybackSession {
        let session = PlaybackSession()
        session.index = startIndex
        session.canPrevious = startIndex > 0
        session.canNext = startIndex < chapters.count - 1
        session.displayTitle = displayDrama.title
        session.coverURL = displayDrama.coverURL
        session.episodeLabels = chapters.map(\.episodeLabel)
        session.onProgress = { [self] session, position, duration in
            guard settings.recordHistory else { return }
            let entry = makeEntry(index: session.index, position: position, duration: duration)
            historyStore.record(entry)
        }
        session.onNext = { [self] session in
            let next = session.index + 1
            guard chapters.indices.contains(next) else { return nil }
            session.index = next
            session.canPrevious = true
            session.canNext = next < chapters.count - 1
            // 预解析命中（修复轮 25）：切集跳过取址
            if let cached = session.cachedEpisode(next) { return cached }
            return await resolveRequest(index: next, startPosition: 0, session: session)
        }
        session.onPrevious = { [self] session in
            let previous = session.index - 1
            guard chapters.indices.contains(previous) else { return nil }
            session.index = previous
            session.canPrevious = previous > 0
            session.canNext = true
            // 预解析命中（修复轮 25）：切集跳过取址
            if let cached = session.cachedEpisode(previous) { return cached }
            return await resolveRequest(index: previous, startPosition: 0, session: session)
        }
        session.onSelectEpisode = { [self] session, index in
            guard chapters.indices.contains(index) else { return nil }
            session.index = index
            session.canPrevious = index > 0
            session.canNext = index < chapters.count - 1
            // 预解析命中（修复轮 25）：选集跳过取址
            if let cached = session.cachedEpisode(index) { return cached }
            return await resolveRequest(index: index, startPosition: 0, session: session)
        }
        session.onRefresh = { [self] session in
            await resolveRequest(index: session.index, startPosition: 0, session: session)
        }
        // 相邻集预解析（修复轮 25）：只取址存缓存，
        // 不推进 index；失败静默（切集时会正常再取）
        session.onPrefetchEpisode = { [self] session, index in
            guard chapters.indices.contains(index),
                  session.cachedEpisode(index) == nil else { return }
            if let request = await resolveRequest(
                index: index, startPosition: 0, session: session
            ) {
                session.episodeCache[index] = (request, Date())
            }
        }
        // 弹幕数据源：模块声明弹幕能力才注入（与原版一致——
        // 弹幕只对有弹幕数据的源可用，其余源渲染层保持空）
        if provider.supportsDanmaku {
            session.danmakuProvider = provider
            let drama = displayDrama
            let allChapters = chapters
            session.danmakuTaskForEpisode = { index in
                guard allChapters.indices.contains(index) else { return nil }
                return ModuleProvider.mediaTask(
                    drama: drama, chapter: allChapters[index],
                    index: index, total: allChapters.count
                )
            }
        }
        return session
    }

    private func resolveRequest(
        index: Int, startPosition: Double, session: PlaybackSession
    ) async -> PlaybackRequest? {
        guard chapters.indices.contains(index) else { return nil }
        do {
            let plan = try await provider.resolveMedia(
                drama: displayDrama,
                chapter: chapters[index],
                index: index,
                total: chapters.count
            )
            guard let request = requestFromPlan(
                plan,
                title: "\(displayDrama.title) · \(chapters[index].episodeLabel)",
                start: startPosition
            ) else {
                session.lastError = "模块没有返回可播放地址"
                return nil
            }
            return request
        } catch {
            session.lastError = error.localizedDescription
            return nil
        }
    }

    /// 播放计划 → 播放请求：地址型与播放列表文本型都可播
    /// （文本型经播放引擎的资源代理在本地合成），全部画质
    /// 变体随请求带走，供清晰度切换与备用线路恢复使用。
    private func requestFromPlan(
        _ plan: MediaPlan, title: String, start: Double
    ) -> PlaybackRequest? {
        guard plan.isPlayable else { return nil }
        let variants = plan.variants.filter(\.isPlayable).map { variant in
            PlaybackVariant(
                quality: variant.quality,
                url: URL(string: variant.url),
                // 同档备用线路随变体带走（双 CDN）：主
                // 地址失败时恢复链先切备用，不必重取流
                backupUrls: variant.backupUrls.compactMap {
                    URL(string: $0)
                },
                playlistText: variant.playlistText.isEmpty ? nil : variant.playlistText,
                headers: variant.headers,
                decryptionKeyHex: variant.decryptionKeyHex
            )
        }
        return PlaybackRequest(
            url: URL(string: plan.url),
            backupUrls: plan.backupUrls.compactMap { URL(string: $0) },
            playlistText: plan.playlistText.isEmpty ? nil : plan.playlistText,
            headers: plan.headers,
            title: title,
            startPosition: start,
            variants: variants,
            quality: plan.quality,
            sourceId: provider.manifest.id,
            expectedDuration: Double(plan.durationMs) / 1000,
            decryptionKeyHex: plan.decryptionKeyHex
        )
        // 403 主机避让在组装处先行：继续播放/切集
        // 取址拿到计划即避开近期 403 主机、优先
        // 备用其他主机（引擎 load 另有兜底）
        .applyingHost403Preference(logContext: "详情页起播")
    }

    private func play(chapter: ChapterItem, index: Int, startPosition: Double? = nil) {
        errorText = nil
        // 续播点（对齐 Flutter _startAt）：显式传入优先；
        // 否则只有「正是历史里那一集（按集号比对）且没看完」
        // 才带进度，其余从头播
        var start = startPosition ?? 0
        if startPosition == nil,
           let entry = historyEntry, !entry.finished,
           Int(chapter.episodeLabel) != nil,
           Int(chapter.episodeLabel) == Int(entry.episodeLabel) {
            start = entry.position
        }
        // 入口留痕（修复轮 32）：继续播放白屏定位——
        // 点按先记一条，之后播放页打开、取址开始各有
        // 一条，三条一对就知道冻在哪一段
        DiaryStore.shared.add(
            "点播放：《\(displayDrama.title)》第 \(chapter.episodeLabel) 集"
                + "，续播点 \(Int(start)) 秒"
        )
        let session = makeSession(startIndex: index)
        // 延迟首播（修复轮 26）：先进播放页再取址——
        // 旧版在详情页等 resolveMedia 完才推页，取址
        // 几秒就原地卡几秒（2.0.9 真机「点继续播放会
        // 卡顿，然后才进入播放界面」）；占位请求只带
        // 标题/续播点、不装载，取址挪进页内做
        let placeholder = PlaybackRequest(
            url: nil,
            title: "\(displayDrama.title) · \(chapter.episodeLabel)",
            startPosition: start,
            sourceId: provider.manifest.id
        )
        let resolve: () async -> PlaybackRequest? = {
            do {
                let plan = try await provider.resolveMedia(
                    drama: displayDrama,
                    chapter: chapter,
                    index: index,
                    total: chapters.count
                )
                guard let resolved = requestFromPlan(
                    plan,
                    title: "\(displayDrama.title) · \(chapter.episodeLabel)",
                    start: start
                ) else {
                    session.lastError = "模块没有返回可播放地址"
                    return nil
                }
                return resolved
            } catch {
                session.lastError = error.localizedDescription
                return nil
            }
        }
        // 单次写入启动值并呈现（修复轮 34）：请求/会话/
        // 取址闭包同属一个值，封面内容不再靠 if let 读
        // 另一个状态；打开留痕（修复轮 33）保留，与
        // PlayerPage 创建/打开两行成链二分白屏卡点
        playerLaunch = PlayerLaunch(
            request: placeholder, session: session,
            initialResolve: resolve
        )
        DiaryStore.shared.add("点播放·已请求打开播放页")
    }

    private func enqueueDownload(chapter: ChapterItem, index: Int) async {
        // VIP 集与「默认包含 VIP 集」偏好（原版批量选集同语义）：
        // 章节标记 vip 且偏好未开时不入队，只提示
        if (chapter.raw["vip"] as? Bool) == true,
           !downloadPreferences.includeVip {
            message = "第 \(chapter.episodeLabel) 集是 VIP 集，"
                + "未加入下载（可在「我的 → 下载」打开默认包含 VIP 集）"
            return
        }
        resolvingIndex = index
        defer { resolvingIndex = nil }
        do {
            _ = try await downloads.enqueueStation(
                provider: provider,
                drama: displayDrama,
                chapter: chapter,
                index: index,
                total: chapters.count
            )
            message = "已加入下载：第 \(chapter.episodeLabel) 集（在「下载」页看进度）"
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// 秒数 → m:ss / h:mm:ss（与 Flutter 版 _clock 同格式）
func clockText(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let rest = total % 60
    func two(_ part: Int) -> String { String(format: "%02d", part) }
    return hours > 0
        ? "\(hours):\(two(minutes)):\(two(rest))"
        : "\(two(minutes)):\(two(rest))"
}
