import SwiftUI

/// 我的页关注/粉丝列表（抖音 1.0.14 followingList/
/// followerList）：点头像/昵称进作者页（复用短
/// 视频模式 AuthorProfileSheet 全屏页），关注列
/// 表可取消关注（确认后调 unfollowAuthor，行留
/// 在原地变「关注」可重新关注，不打乱分页游标），
/// 滚到底自动翻页、下拉刷新。数据全由源给，宿主
/// 只呈现；失败/未登录呈现源回的 message。
enum SocialListKind {
    case following
    case followers

    var title: String {
        switch self {
        case .following: return "关注"
        case .followers: return "粉丝"
        }
    }

    var emptyText: String {
        switch self {
        case .following: return "暂无关注"
        case .followers: return "暂无粉丝"
        }
    }
}

struct SocialListView: View {
    let provider: ModuleProvider
    let kind: SocialListKind
    /// 关注数增减回调（取消 -1 / 重新关注 +1）：
    /// 我的页顶部数字即时跟随，不等 status 快照
    var onFollowingCountChange: (Int) -> Void = { _ in }

    @State private var items: [SocialUserItem] = []
    @State private var cursor = SocialListCursor()
    @State private var hasMore = true
    @State private var total = 0
    @State private var loading = false
    @State private var hasLoaded = false
    @State private var loadFailed = false
    @State private var errorMessage: String?
    /// 下拉刷新待替换：新首页回来前保留旧列表，
    /// 不先清空造成列表塌陷跳动
    @State private var replacing = false
    /// 正在取消/重新关注的条目 id（按钮转圈防连点）
    @State private var busyIds: Set<String> = []
    /// 加载中又下拉刷新：记待补拉，当前页回来
    /// 后自动 reload，不再把下拉吞掉
    @State private var pendingReload = false
    /// 待确认取消关注的条目
    @State private var pendingUnfollow: SocialUserItem?
    /// 失败提示（源 message 原样呈现）
    @State private var notice: String?
    /// 作者页全屏呈现目标 + 打开时的关注态（关页
    /// 时比对，关注列表里在作者页取关也要同步
    /// 我的页关注数）
    @State private var selectedAuthor: SocialUserItem?
    @State private var authorInitialFollowing = false
    @State private var authorFinalFollowing = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if total > items.count {
                    Text("共 \(ShortCount.text(total)) 人")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(
                            maxWidth: .infinity,
                            alignment: .leading)
                        .padding(.vertical, 10)
                }
                if items.isEmpty {
                    emptyState
                } else {
                    ForEach(items) { item in
                        row(item)
                            .onAppear {
                                if item.id == items.last?.id {
                                    Task { await loadMore() }
                                }
                            }
                        Divider()
                            .padding(.leading, 60)
                    }
                    footer
                }
            }
            .padding(.horizontal, 16)
        }
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await reload() }
        .task {
            if !hasLoaded { await loadMore() }
        }
        // 作者页复用短视频模式全屏页（封面/头像/
        // 获赞关注粉丝/作品网格），关页同步关注态
        .fullScreenCover(
            item: $selectedAuthor,
            onDismiss: {
                if kind == .following,
                   authorInitialFollowing
                    != authorFinalFollowing {
                    onFollowingCountChange(
                        authorFinalFollowing ? 1 : -1)
                }
            }
        ) { item in
            AuthorProfileSheet(
                provider: provider,
                secUid: item.secUid,
                uid: item.uid,
                seedName: item.nickname,
                seedAvatar: item.avatar,
                seedFollowing: item.following,
                onFollowingChange: { following in
                    authorFinalFollowing = following
                    setFollowing(id: item.id, following)
                }
            )
        }
        .confirmationDialog(
            "取消关注「\(pendingUnfollow?.nickname.isEmpty == false ? pendingUnfollow?.nickname ?? "" : "该作者")」？",
            isPresented: Binding(
                get: { pendingUnfollow != nil },
                set: { if !$0 { pendingUnfollow = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("取消关注", role: .destructive) {
                if let item = pendingUnfollow {
                    Task { await toggleFollow(item) }
                }
                pendingUnfollow = nil
            }
            Button("再想想", role: .cancel) {
                pendingUnfollow = nil
            }
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { notice != nil },
                set: { if !$0 { notice = nil } }
            )
        ) {
            Button("好", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if loading {
            VStack(spacing: 10) {
                ProgressView()
                Text("加载中…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else if let errorMessage {
            VStack(spacing: 12) {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    Task { await reload() }
                }
                .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else if hasLoaded {
            Text(kind.emptyText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
        }
    }

    @ViewBuilder
    private var footer: some View {
        if loading {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        } else if loadFailed {
            Button("加载失败，点此重试") {
                Task { await loadMore(force: true) }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        } else if !hasMore {
            Text("没有更多了")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        }
    }

    private func row(_ item: SocialUserItem) -> some View {
        HStack(spacing: 12) {
            // 整行（除关注钮）可点进作者页：身份块
            // 按钮撑满剩余宽度，右半边空白与
            // chevron 都在命中区内；没 secUid 时
            // 作者页拉不到资料，不给点并弱提示
            if item.secUid.isEmpty {
                identity(item)
                Spacer(minLength: 8)
            } else {
                Button {
                    Haptics.tap()
                    authorInitialFollowing = item.following
                    authorFinalFollowing = item.following
                    selectedAuthor = item
                } label: {
                    HStack(spacing: 12) {
                        identity(item)
                        Spacer(minLength: 8)
                        if kind == .followers {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    "\(item.nickname)的主页")
            }
            if kind == .following {
                followButton(item)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func identity(_ item: SocialUserItem) -> some View {
        HStack(spacing: 12) {
            avatar(item)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.nickname.isEmpty
                    ? "抖音用户" : item.nickname)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !subtitle(item).isEmpty {
                    Text(subtitle(item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if item.secUid.isEmpty {
                    // 资料不完整弱提示：旧版整行静默
                    // 不可点，用户不知道为什么
                    Text("资料不完整，无法打开主页")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
    }

    /// 简介优先，没简介退抖音号，再退粉丝数；
    /// 都没有不摆假文案
    private func subtitle(_ item: SocialUserItem) -> String {
        if !item.bio.isEmpty { return item.bio }
        if !item.douyinId.isEmpty {
            return "抖音号：\(item.douyinId)"
        }
        if item.followerCount > 0 {
            return "\(ShortCount.text(item.followerCount)) 粉丝"
        }
        return ""
    }

    private func avatar(_ item: SocialUserItem) -> some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.06))
            if item.avatar.isEmpty {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
            } else {
                CoverImageView(
                    url: CoverURL.make(item.avatar),
                    maxPixelSize: 192)
                    .frame(width: 48, height: 48)
                    .clipped()
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(Circle())
    }

    /// 关注列表行尾按钮：已关注显示「取消关注」
    /// （点后先确认），取消后变红「关注」可重新
    /// 关注；行不移除，分页游标不受影响
    private func followButton(_ item: SocialUserItem) -> some View {
        Button {
            if item.following {
                Haptics.tap()
                pendingUnfollow = item
            } else {
                Task { await toggleFollow(item) }
            }
        } label: {
            Group {
                if busyIds.contains(item.id) {
                    ProgressView().controlSize(.small)
                } else {
                    Text(item.following ? "取消关注" : "关注")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .foregroundStyle(
                item.following ? Color.primary : Color.white)
            .background(
                item.following
                    ? Color.primary.opacity(0.08) : Color.red,
                in: Capsule())
            // 胶囊视觉 32 高不变，命中区补到 44
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busyIds.contains(item.id))
    }

    // MARK: - 数据

    private func reload() async {
        // 加载中下拉不吞：记待补拉，当前请求
        // 收尾后自动再拉首页
        guard !loading else {
            pendingReload = true
            return
        }
        cursor = SocialListCursor()
        hasMore = true
        replacing = true
        loadFailed = false
        errorMessage = nil
        await loadMore()
    }

    /// 翻一页：游标原样交回源；整页都是已见条目
    /// （去重后无新增）时自动续翻，最多连翻 3 页
    /// 防打源；游标不前进即停，防反复请求同一页
    private func loadMore(force: Bool = false) async {
        guard !loading, hasMore || force else { return }
        loading = true
        defer {
            loading = false
            if pendingReload {
                pendingReload = false
                Task { await reload() }
            }
        }
        for _ in 0..<3 {
            let page: SocialListPage?
            switch kind {
            case .following:
                page = await provider.followingList(
                    cursor: cursor)
            case .followers:
                page = await provider.followerList(
                    cursor: cursor)
            }
            guard let page else {
                loadFailed = true
                replacing = false
                if items.isEmpty {
                    errorMessage = "列表加载失败，请稍后重试"
                }
                return
            }
            hasLoaded = true
            guard page.ok else {
                loadFailed = true
                replacing = false
                if items.isEmpty {
                    errorMessage = !page.message.isEmpty
                        ? page.message
                        : page.needLogin
                            ? "请先登录抖音"
                            : "列表加载失败，请稍后重试"
                }
                return
            }
            loadFailed = false
            errorMessage = nil
            if replacing || page.total > 0 {
                total = page.total
            }
            var seen = replacing
                ? Set<String>() : Set(items.map(\.id))
            let fresh = page.items.filter {
                seen.insert($0.id).inserted
            }
            if replacing {
                items = fresh
                replacing = false
            } else {
                items += fresh
            }
            let advanced = page.cursor != cursor
            cursor = page.cursor
            hasMore = page.hasMore && advanced
                && !page.items.isEmpty
            if !fresh.isEmpty || !hasMore { return }
        }
    }

    /// 取消关注走 unfollowAuthor，重新关注走既有
    /// followAuthor；以源回包 followingAuthor 校
    /// 准行状态，失败不翻转、呈现源文案
    private func toggleFollow(_ item: SocialUserItem) async {
        guard !busyIds.contains(item.id) else { return }
        busyIds.insert(item.id)
        defer { busyIds.remove(item.id) }
        Haptics.tap()
        let target = !item.following
        let data = target
            ? await provider.followAuthor(
                secUid: item.secUid, uid: item.uid,
                follow: true)
            : await provider.unfollowAuthor(
                secUid: item.secUid, uid: item.uid)
        guard let data, JSON.dictBool(data["ok"]) else {
            Haptics.error()
            let message = JSON.dictString(data?["message"])
            notice = !message.isEmpty
                ? message
                : JSON.dictBool(data?["needLogin"])
                    ? "请先登录抖音"
                    : target
                        ? "关注未生效，请稍后重试"
                        : "取消关注未生效，请稍后重试"
            return
        }
        let following = data["followingAuthor"] != nil
            ? JSON.dictBool(data["followingAuthor"])
            : target
        if following != item.following {
            setFollowing(id: item.id, following)
            onFollowingCountChange(following ? 1 : -1)
        }
        Haptics.success()
    }

    private func setFollowing(id: String, _ following: Bool) {
        guard let index = items.firstIndex(
            where: { $0.id == id }) else { return }
        items[index].following = following
    }
}
