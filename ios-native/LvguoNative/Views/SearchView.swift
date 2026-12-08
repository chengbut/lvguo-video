import SwiftUI

/// 搜索页：在当前站源中搜索（对齐 Flutter SearchPage 的形态：
/// 搜索框 + 最近搜索 + 结果网格进详情），走 ModuleProvider.search。
struct SearchView: View {
    @EnvironmentObject private var store: ModuleStore
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var items: [DramaItem] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorText: String?
    @State private var recents: [String] = []

    private var recentsFile: URL {
        store.dataDirectory.appendingPathComponent("recent-searches.json")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if submittedQuery.isEmpty {
                    recentsSection
                } else if loading && items.isEmpty {
                    ProgressView("正在搜索…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                } else if let errorText, items.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("搜索失败")
                            .font(.headline)
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if items.isEmpty {
                    // 空状态统一（修复轮 15，UI-2）
                    ContentUnavailableView(
                        "没有找到相关内容",
                        systemImage: "magnifyingglass",
                        description: Text("换个关键词试试。")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else if let provider = store.currentProvider() {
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
                                Task { await loadMore() }
                            }
                            .font(.footnote.weight(.medium))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                    }
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 104), spacing: 12)],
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
                        }
                    }
                    if hasMore {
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
                }
            }
            .padding()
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
        .onAppear {
            recents = (AppData.readJSON(recentsFile) as? [Any])?
                .compactMap { $0 as? String } ?? []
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

    @MainActor
    private func submit() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, store.currentProvider() != nil else { return }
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
        guard let provider = store.currentProvider() else { return }
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let result = try await provider.search(page: 1, query: submittedQuery)
            items = result.items
            page = 1
            hasMore = result.hasMore
            // 封面预取（修复轮 15，F4）
            CoverImageCache.prefetch(
                urls: items.compactMap { URL(string: $0.coverURL) }
            )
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
    private func loadMore() async {
        guard let provider = store.currentProvider(), hasMore, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let next = page + 1
            let result = try await provider.search(page: next, query: submittedQuery)
            items.append(contentsOf: result.items)
            page = next
            hasMore = result.hasMore
            errorText = result.warning.isEmpty ? nil : result.warning
            // 只预取新一页（批次 B）：旧页封面已预取过，
            // 不再每翻一页把全部结果重拉一遍
            CoverImageCache.prefetch(
                urls: result.items.compactMap { URL(string: $0.coverURL) }
            )
        } catch {
            errorText = error.localizedDescription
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
