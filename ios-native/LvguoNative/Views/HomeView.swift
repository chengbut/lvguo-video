import SwiftUI

/// 首页：站源模式接当前模块的真实数据（分类 + 列表），
/// 文件源模式列出已配置的文件源（与资源页同一份数据），
/// 点开进浏览页 / HTTP 直链直接播（对齐 Flutter 版信息架构）。
struct HomeView: View {
    @EnvironmentObject private var store: ModuleStore
    @EnvironmentObject private var fileStore: FileSourceStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var blurState: CoverBlurState
    @State private var sourceKind: SourceKind = .station

    @State private var categories: [CatalogCategory] = []
    @State private var selectedCategory = ""
    @State private var items: [DramaItem] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerRow
                    GlassSegmentedControl(selection: $sourceKind)
                    if sourceKind == .station {
                        stationContent
                    } else {
                        fileContent
                    }
                }
                .padding()
                .animation(.easeInOut(duration: 0.2), value: sourceKind)
            }
            // 紧凑自定义头（修复轮 15，UI-1）：系统大标题栏
            // 约 120pt、内容自屏幕约 21% 处才开始；隐藏
            // 系统标题栏、自绘一行「标题 + 搜索」与分段
            // 控件同屏，内容起点上移到安全区下沿。其余
            // 四个 Tab 根页改 .inline 小标题统一口径
            .toolbar(.hidden, for: .navigationBar)
            .task(id: store.currentSourceId) {
                await reloadFromModule()
            }
        }
    }

    /// 自定义页头：标题与站源侧按钮（封面模糊眼睛、
    /// 搜索）一行放完，按钮走原生玻璃圆形底
    private var headerRow: some View {
        HStack(spacing: 8) {
            Text("首页")
                .font(.title2.weight(.bold))
            Spacer()
            if sourceKind == .station {
                // 封面模糊眼睛按钮（外观设置开启「封面模糊
                // 按钮」才出现）：切换会话模糊模式 全部 ↔ 关闭
                if appearance.blurCoversButton {
                    Button {
                        blurState.toggle()
                    } label: {
                        Image(systemName: blurState.mode == "off"
                            ? "eye.slash" : "eye")
                            .frame(width: 38, height: 38)
                            .glassEffect(.regular.interactive(), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                NavigationLink {
                    SearchView()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 38, height: 38)
                        .glassEffect(.regular.interactive(), in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 站源模式

    @ViewBuilder
    private var stationContent: some View {
        if store.currentModule == nil {
            // 空状态统一到 ContentUnavailableView（修复轮 15，UI-2）
            ContentUnavailableView(
                "还没有可用的站源模块",
                systemImage: "puzzlepiece.extension",
                description: Text(store.providerError() ?? "去「资源」页从 URL 安装一个模块，或先装内置示例模块验证链路。")
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            if !categories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(categories) { category in
                            Button {
                                guard selectedCategory != category.id else { return }
                                selectedCategory = category.id
                                Task { await loadFirstPage() }
                            } label: {
                                Text(category.name)
                                    .font(.subheadline.weight(
                                        selectedCategory == category.id ? .semibold : .regular
                                    ))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(
                                selectedCategory == category.id
                                    ? .regular.tint(.green.opacity(0.35))
                                    : .regular,
                                in: Capsule()
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if let errorText {
                VStack(alignment: .leading, spacing: 8) {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Button("重试") { Task { await reloadFromModule() } }
                        .font(.footnote)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .glassEffect(.regular.tint(.red.opacity(0.08)), in: RoundedRectangle(cornerRadius: 16))
            }

            if loading && items.isEmpty {
                ProgressView("正在加载…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
            } else if items.isEmpty && errorText == nil && !loading {
                ContentUnavailableView(
                    "这个分类暂时没有内容",
                    systemImage: "film.stack",
                    description: Text("换个分类看看。")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else if let provider = store.currentProvider() {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 104), spacing: 12)],
                    spacing: 14
                ) {
                    ForEach(items) { item in
                        NavigationLink {
                            DramaDetailView(provider: provider, item: item)
                        } label: {
                            DramaCell(
                                item: item, moduleId: provider.manifest.id
                            )
                        }
                        .buttonStyle(.plain)
                        // 分页提前量（修复轮 15，F4）：滚到
                        // 距尾部约两行时就预拉下一页，不等
                        // 滚到底再点「加载更多」
                        .onAppear {
                            if hasMore, !loadingMore,
                               let index = items.firstIndex(where: { $0.id == item.id }),
                               index >= items.count - 6 {
                                Task { await loadNextPage() }
                            }
                        }
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: items.map(\.id))
                if hasMore {
                    Button {
                        Task { await loadNextPage() }
                    } label: {
                        if loadingMore {
                            ProgressView()
                        } else {
                            Text("加载更多")
                                .font(.subheadline)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: Capsule())
                }
            }
        }
    }

    @ViewBuilder
    private var fileContent: some View {
        if fileStore.sources.isEmpty {
            ContentUnavailableView(
                "还没有文件源",
                systemImage: "folder.badge.plus",
                description: Text("去「资源」页添加 WebDAV / FTP / HTTP 直链，或天翼 / 移动云盘。")
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            VStack(spacing: 10) {
                ForEach(fileStore.sources) { source in
                    NavigationLink {
                        FileSourceOpenView(source: source)
                    } label: {
                        FileSourceRow(source: source)
                            .padding(14)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
    }

    // MARK: - 数据加载

    @MainActor
    private func reloadFromModule() async {
        categories = []
        items = []
        selectedCategory = ""
        errorText = nil
        guard let provider = store.currentProvider() else {
            if let message = store.providerError() {
                errorText = message
            }
            return
        }
        loading = true
        defer { loading = false }
        do {
            categories = try await provider.categories()
            selectedCategory = categories.first?.id ?? ""
            if !selectedCategory.isEmpty {
                // loadFirstPage 自己管理 loading，这里先放下外层标记避免叠加
                loading = false
                await loadFirstPage()
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    @MainActor
    private func loadFirstPage() async {
        guard let provider = store.currentProvider(), !selectedCategory.isEmpty else { return }
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let result = try await provider.catalogPage(page: 1, category: selectedCategory)
            items = result.items
            page = 1
            hasMore = result.hasMore
            prefetchCovers()
            if !result.warning.isEmpty {
                errorText = result.warning
            }
        } catch {
            errorText = error.localizedDescription
            items = []
            hasMore = false
        }
    }

    @MainActor
    private func loadNextPage() async {
        guard let provider = store.currentProvider(), hasMore, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let next = page + 1
            let result = try await provider.catalogPage(page: next, category: selectedCategory)
            items.append(contentsOf: result.items)
            page = next
            hasMore = result.hasMore
            prefetchCovers()
        } catch {
            errorText = error.localizedDescription
        }
    }

    /// 封面预取（修复轮 15，F4）：已加载条目的封面先入
    /// 内存缓存，快滑到时直接命中、不再白格等网络
    private func prefetchCovers() {
        CoverImageCache.prefetch(
            urls: items.compactMap { URL(string: $0.coverURL) }
        )
    }
}

/// 列表格子：封面 + 标题 + 集数（封面为空时用玻璃占位）
private struct DramaCell: View {
    let item: DramaItem
    var moduleId: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(.quaternary)
                if item.coverURL.isEmpty {
                    Image(systemName: "play.rectangle.on.rectangle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                } else {
                    // 自建封面加载器（修复轮 15，F1）：
                    // 内存缓存 + 降采样 + 淡入
                    CoverImageView(url: URL(string: item.coverURL))
                }
            }
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .coverBlur(source: moduleId, explore: true)

            Text(item.title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                // 预留两行高度（修复轮 15，UI-3）：一行
                // 标题与两行标题的格子等高，网格行对齐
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
