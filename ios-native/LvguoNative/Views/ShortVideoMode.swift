import SwiftUI
import UIKit

/// 短视频模式呈现层（抖音 1.0.13）：源提供功能与
/// 数据，宿主只呈现——右侧点赞/评论/收藏/分享栏、
/// 底部作者文案、半屏评论、作者个人页。动作全部
/// 经 provider accountEntry 交模块，失败/未登录只
/// 呈现模块回的 message，不合成状态。

enum ShortCount {
    static func text(_ value: Int) -> String {
        if value >= 100_000_000 {
            return String(
                format: "%.1f亿", Double(value) / 100_000_000)
        }
        if value >= 10_000 {
            return String(format: "%.1f万", Double(value) / 10_000)
        }
        return "\(max(0, value))"
    }
}

/// 头像圆图：无图回落人形图标
struct ShortAvatarView: View {
    let url: String
    var size: CGFloat = 48

    var body: some View {
        Group {
            if url.isEmpty {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(.white.opacity(0.85))
            } else {
                CoverImageView(
                    url: CoverURL.make(url), maxPixelSize: 192)
                    .frame(width: size, height: size)
                    .clipped()
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay {
            Circle().stroke(.white.opacity(0.9), lineWidth: 1.5)
        }
    }
}

/// 系统分享面板包装（shortShare 回 shareUrl 后呈现）
private struct ActivityShareView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(
        context: Context
    ) -> UIActivityViewController {
        UIActivityViewController(
            activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(
        _ controller: UIActivityViewController, context: Context
    ) {}
}

/// 右侧栏 + 底部作者文案（叠在推荐流条目上）。
/// 状态初值取条目字段，点按乐观翻转、模块回包
/// 校准；needLogin/失败回滚并提示模块文案
struct ShortVideoOverlay: View {
    let item: DramaItem
    let provider: ModuleProvider
    let bottomInset: CGFloat
    /// 作者页打开/关闭通知格子暂停/续播，防详情双声
    var onAuthorSheetChange: (Bool) -> Void = { _ in }

    /// 点赞/收藏/关注状态进程缓存：格子被 LazyVStack
    /// 回收重建后按条目 id 恢复，不 revert 成旧值
    private struct RailState {
        var liked: Bool
        var likeCount: Int
        var collected: Bool
        var collectCount: Int
        var following: Bool
    }
    private static var railCache: [String: RailState] = [:]

    @State private var liked: Bool
    @State private var likeCount: Int
    @State private var collected: Bool
    @State private var collectCount: Int
    @State private var following: Bool
    @State private var showComments = false
    @State private var showAuthor = false
    @State private var shareItems: [Any]?
    @State private var notice: String?
    @State private var busy: Set<String> = []

    init(item: DramaItem, provider: ModuleProvider,
         bottomInset: CGFloat,
         onAuthorSheetChange: @escaping (Bool) -> Void = { _ in }) {
        self.item = item
        self.provider = provider
        self.bottomInset = bottomInset
        self.onAuthorSheetChange = onAuthorSheetChange
        let cached = Self.railCache[item.id]
        _liked = State(initialValue: cached?.liked ?? item.liked)
        _likeCount = State(
            initialValue: cached?.likeCount ?? item.likeCount)
        _collected = State(
            initialValue: cached?.collected ?? item.collected)
        _collectCount = State(
            initialValue: cached?.collectCount ?? item.collectCount)
        _following = State(
            initialValue: cached?.following
                ?? item.followingAuthor)
    }

    private func cacheRailState() {
        Self.railCache[item.id] = RailState(
            liked: liked, likeCount: likeCount,
            collected: collected, collectCount: collectCount,
            following: following)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            // 底部作者 + 文案 + 音乐（左列，避右侧栏）
            VStack(alignment: .leading, spacing: 6) {
                Spacer()
                if !item.author.isEmpty {
                    Text("@\(item.author)")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .shadow(radius: 4)
                }
                if !item.caption.isEmpty {
                    Text(item.caption)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(3)
                        .shadow(radius: 4)
                }
                if !item.musicTitle.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "music.note")
                        Text(item.musicAuthor.isEmpty
                            ? item.musicTitle
                            : "\(item.musicTitle) · \(item.musicAuthor)")
                            .lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(radius: 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 16)
            .padding(.trailing, 84)
            // 信息胶囊（剧名/集数）在更下方，文案列
            // 抬到胶囊上方不重叠
            .padding(.bottom, bottomInset + 52)
            .allowsHitTesting(false)

            // 右侧栏：头像+关注 / 点赞 / 评论 / 收藏 / 分享
            VStack(spacing: 18) {
                Spacer()
                VStack(spacing: 2) {
                    Button {
                        Haptics.tap()
                        showAuthor = true
                    } label: {
                        ShortAvatarView(url: item.authorAvatar)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("作者主页")
                    if !following {
                        Button {
                            toggleFollow()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(
                                    size: 13, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 20, height: 20)
                                .background(.red, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .offset(y: -10)
                        .accessibilityLabel("关注作者")
                    }
                }
                railButton(
                    icon: liked ? "heart.fill" : "heart",
                    tint: liked ? .red : .white,
                    count: likeCount, label: "点赞"
                ) { toggleLike() }
                railButton(
                    icon: "bubble.right.fill", tint: .white,
                    count: item.commentCount, label: "评论"
                ) {
                    Haptics.tap()
                    showComments = true
                }
                railButton(
                    icon: collected ? "star.fill" : "star",
                    tint: collected ? .yellow : .white,
                    count: collectCount, label: "收藏"
                ) { toggleCollect() }
                railButton(
                    icon: "arrowshape.turn.up.right.fill",
                    tint: .white,
                    count: item.shareCount, label: "分享"
                ) { share() }
            }
            .padding(.trailing, 10)
            .padding(.bottom, bottomInset + 44)

            if let notice {
                Text(notice)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        .black.opacity(0.65), in: Capsule())
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, bottomInset + 130)
                    .transition(.opacity)
            }
        }
        .onChange(of: liked) { _, _ in cacheRailState() }
        .onChange(of: collected) { _, _ in cacheRailState() }
        .onChange(of: following) { _, _ in cacheRailState() }
        .onChange(of: showAuthor) { _, open in
            onAuthorSheetChange(open)
        }
        .sheet(isPresented: $showComments) {
            ShortCommentsSheet(item: item, provider: provider)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showAuthor) {
            AuthorProfileSheet(
                provider: provider,
                secUid: item.authorSecUid,
                uid: item.authorUid,
                seedName: item.author,
                seedAvatar: item.authorAvatar,
                seedFollowing: following,
                onFollowingChange: { following = $0 }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: Binding(
            get: { shareItems != nil },
            set: { if !$0 { shareItems = nil } }
        )) {
            if let shareItems {
                ActivityShareView(items: shareItems)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private func railButton(
        icon: String, tint: Color, count: Int, label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(tint)
                    .shadow(radius: 5)
                Text(ShortCount.text(count))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(radius: 4)
            }
            .frame(width: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func showNotice(_ text: String) {
        withAnimation(GlassAnim.fade) { notice = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            withAnimation(GlassAnim.fade) { notice = nil }
        }
    }

    /// 写动作结果校准：ok 认模块回的状态字段；
    /// needLogin/失败回滚乐观翻转并提示
    private func applyResult(
        _ data: [String: Any]?, rollback: () -> Void,
        confirm: ([String: Any]) -> Void
    ) {
        guard let data else {
            rollback()
            showNotice("操作失败，请稍后重试")
            return
        }
        if JSON.dictBool(data["ok"]) {
            confirm(data)
            Haptics.success()
            return
        }
        rollback()
        let message = JSON.dictString(data["message"])
        showNotice(message.isEmpty
            ? (JSON.dictBool(data["needLogin"])
                ? "请先登录抖音" : "操作未生效，请稍后重试")
            : message)
        Haptics.error()
    }

    private func toggleLike() {
        guard !busy.contains("like") else { return }
        busy.insert("like")
        let target = !liked
        liked = target
        likeCount = max(0, likeCount + (target ? 1 : -1))
        Haptics.tap()
        Task {
            let data = await provider.shortLike(
                item: item, like: target)
            busy.remove("like")
            applyResult(data, rollback: {
                liked = !target
                likeCount = max(
                    0, likeCount + (target ? -1 : 1))
            }, confirm: { data in
                if data["liked"] != nil {
                    liked = JSON.dictBool(data["liked"])
                }
            })
        }
    }

    private func toggleCollect() {
        guard !busy.contains("collect") else { return }
        busy.insert("collect")
        let target = !collected
        collected = target
        collectCount = max(0, collectCount + (target ? 1 : -1))
        Haptics.tap()
        Task {
            let data = await provider.shortCollect(
                item: item, collect: target)
            busy.remove("collect")
            applyResult(data, rollback: {
                collected = !target
                collectCount = max(
                    0, collectCount + (target ? -1 : 1))
            }, confirm: { data in
                if data["collected"] != nil {
                    collected = JSON.dictBool(data["collected"])
                }
            })
        }
    }

    private func toggleFollow() {
        guard !busy.contains("follow") else { return }
        busy.insert("follow")
        following = true
        Haptics.tap()
        Task {
            let data = await provider.followAuthor(
                secUid: item.authorSecUid, uid: item.authorUid,
                follow: true)
            busy.remove("follow")
            applyResult(data, rollback: {
                following = false
            }, confirm: { data in
                if data["followingAuthor"] != nil {
                    following = JSON.dictBool(
                        data["followingAuthor"])
                }
            })
        }
    }

    private func share() {
        Haptics.tap()
        Task {
            let data = await provider.shortShare(item: item)
            let urlText = JSON.dictString(data?["shareUrl"])
            let fallback = item.shareURL
            let text = urlText.isEmpty ? fallback : urlText
            guard let url = URL(string: text),
                  url.scheme?.hasPrefix("http") == true else {
                showNotice("暂无可分享链接")
                return
            }
            let title = JSON.dictString(data?["title"])
            shareItems = title.isEmpty
                ? [url] : [title, url]
        }
    }
}

/// 半屏评论：分页 + 楼中楼展开 + 发表/回复。
/// 未登录只读，发表回 needLogin 呈现模块文案
struct ShortCommentsSheet: View {
    let item: DramaItem
    let provider: ModuleProvider

    @State private var comments: [ShortCommentItem] = []
    @State private var cursor = 0
    @State private var hasMore = true
    @State private var total = 0
    @State private var loading = false
    @State private var message: String?
    @State private var input = ""
    @State private var replyTarget: ShortCommentItem?
    /// 楼中楼回复的顶层评论 id（reply_id），回复
    /// 本身 id 走 reply_to_reply_id，与源契约对齐
    @State private var replyParentId = ""
    @State private var posting = false
    @State private var replies: [String: [ShortCommentItem]] = [:]
    @State private var repliesLoading: Set<String> = []
    @State private var repliesCursor: [String: Int] = [:]
    @State private var repliesHasMore: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            Text(total > 0 ? "\(ShortCount.text(total)) 条评论"
                : "评论")
                .font(.subheadline.weight(.semibold))
                .padding(.vertical, 12)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if comments.isEmpty, !loading {
                        Text(message ?? "暂无评论，来抢沙发")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                    }
                    ForEach(comments) { comment in
                        commentRow(
                            comment, isReply: false,
                            parentId: comment.id)
                            .onAppear {
                                if comment.id == comments.last?.id {
                                    Task { await loadMore() }
                                }
                            }
                        if let rows = replies[comment.id] {
                            ForEach(rows) { reply in
                                commentRow(
                                    reply, isReply: true,
                                    parentId: comment.id)
                                    .padding(.leading, 44)
                            }
                            if repliesHasMore.contains(comment.id) {
                                Button(repliesLoading
                                    .contains(comment.id)
                                    ? "加载中…" : "展开更多回复") {
                                    Task {
                                        await loadReplies(comment)
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 44)
                            }
                        }
                    }
                    if loading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                }
                .padding(16)
            }
            Divider()
            if let replyTarget {
                HStack(spacing: 6) {
                    Text("回复 @\(replyTarget.nickname)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("取消") {
                        self.replyTarget = nil
                        self.replyParentId = ""
                    }
                        .font(.caption)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            HStack(spacing: 10) {
                TextField("说点什么…", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .onSubmit { post() }
                Button("发送") { post() }
                    .font(.subheadline.weight(.semibold))
                    .disabled(posting || input
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                        .isEmpty)
            }
            .padding(12)
        }
        .task { await loadMore() }
    }

    private func commentRow(
        _ comment: ShortCommentItem, isReply: Bool,
        parentId: String
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ShortAvatarView(
                url: comment.avatar, size: isReply ? 28 : 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(comment.nickname.isEmpty
                    ? "抖音用户" : comment.nickname)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(comment.text)
                    .font(.subheadline)
                HStack(spacing: 12) {
                    if !comment.timeText.isEmpty {
                        Text(comment.timeText)
                    }
                    if !comment.ipLabel.isEmpty {
                        Text(comment.ipLabel)
                    }
                    Button("回复") {
                        replyTarget = comment
                        replyParentId = parentId
                    }
                    if !isReply, comment.replyCount > 0,
                       replies[comment.id] == nil {
                        Button(repliesLoading.contains(comment.id)
                            ? "加载中…"
                            : "展开 \(comment.replyCount) 条回复") {
                            Task { await loadReplies(comment) }
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(spacing: 2) {
                Image(systemName: "heart")
                    .font(.system(size: 14))
                Text(ShortCount.text(comment.likeCount))
                    .font(.caption2)
            }
            .foregroundStyle(.secondary)
        }
    }

    private func loadMore() async {
        guard hasMore, !loading else { return }
        loading = true
        defer { loading = false }
        guard let page = await provider.shortComments(
            item: item, cursor: cursor
        ) else {
            if comments.isEmpty {
                message = "评论加载失败，请稍后重试"
            }
            hasMore = false
            return
        }
        var seen = Set(comments.map(\.id))
        comments += page.items.filter {
            seen.insert($0.id).inserted
        }
        hasMore = page.hasMore && page.cursor != cursor
        cursor = page.cursor
        if page.total > 0 { total = page.total }
        if !page.message.isEmpty, comments.isEmpty {
            message = page.message
        }
    }

    private func loadReplies(_ comment: ShortCommentItem) async {
        guard !repliesLoading.contains(comment.id) else { return }
        repliesLoading.insert(comment.id)
        defer { repliesLoading.remove(comment.id) }
        let cursor = repliesCursor[comment.id] ?? 0
        guard let page = await provider.shortComments(
            item: item, cursor: cursor, replyId: comment.id
        ) else {
            if replies[comment.id] == nil {
                replies[comment.id] = []
            }
            repliesHasMore.remove(comment.id)
            return
        }
        var seen = Set((replies[comment.id] ?? []).map(\.id))
        replies[comment.id, default: []] += page.items.filter {
            seen.insert($0.id).inserted
        }
        // cursor 不前进则停，防反复请求同一页
        if page.hasMore, page.cursor != cursor {
            repliesCursor[comment.id] = page.cursor
            repliesHasMore.insert(comment.id)
        } else {
            repliesHasMore.remove(comment.id)
        }
    }

    private func post() {
        let text = input.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !text.isEmpty, !posting else { return }
        posting = true
        Task {
            let target = replyTarget
            let data = await provider.shortCommentPost(
                item: item, text: text,
                replyId: replyParentId,
                replyToId: target != nil
                    && target?.id != replyParentId
                    ? target?.id ?? "" : "")
            posting = false
            if let data, JSON.dictBool(data["ok"]) {
                Haptics.success()
                input = ""
                let parentId = replyParentId
                replyTarget = nil
                replyParentId = ""
                // 发表后刷新首屏/楼中楼看新评论
                if !parentId.isEmpty,
                   let parent = comments.first(
                    where: { $0.id == parentId }) {
                    replies[parentId] = nil
                    repliesCursor[parentId] = nil
                    await loadReplies(parent)
                } else {
                    comments = []
                    cursor = 0
                    hasMore = true
                    await loadMore()
                }
            } else {
                Haptics.error()
                let text = JSON.dictString(data?["message"])
                message = text.isEmpty
                    ? "评论未发送，请稍后重试" : text
            }
        }
    }
}

/// 作者个人页：封面/头像/获赞/关注/粉丝/简介/
/// 抖音号 + 关注按钮 + 作品网格分页，点作品进详情
struct AuthorProfileSheet: View {
    let provider: ModuleProvider
    let secUid: String
    let uid: String
    let seedName: String
    let seedAvatar: String
    var onFollowingChange: (Bool) -> Void = { _ in }

    @State private var profile: AuthorProfileData?
    @State private var following: Bool
    @State private var loading = true
    @State private var loadingMore = false
    @State private var followBusy = false

    init(provider: ModuleProvider, secUid: String, uid: String,
         seedName: String, seedAvatar: String,
         seedFollowing: Bool,
         onFollowingChange: @escaping (Bool) -> Void = { _ in }) {
        self.provider = provider
        self.secUid = secUid
        self.uid = uid
        self.seedName = seedName
        self.seedAvatar = seedAvatar
        self.onFollowingChange = onFollowingChange
        _following = State(initialValue: seedFollowing)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    header
                    worksGrid
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .task { await load() }
    }

    private var header: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .bottomLeading) {
                if let cover = profile?.cover, !cover.isEmpty {
                    CoverImageView(
                        url: CoverURL.make(cover),
                        maxPixelSize: 720)
                        .frame(height: 150)
                        .frame(maxWidth: .infinity)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [Color(white: 0.25),
                                 Color(white: 0.08)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 150)
                }
                ShortAvatarView(
                    url: profile?.avatar.isEmpty == false
                        ? profile?.avatar ?? "" : seedAvatar,
                    size: 72)
                    .padding(.leading, 16)
                    .offset(y: 24)
            }
            .padding(.bottom, 24)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(profile?.nickname.isEmpty == false
                        ? profile?.nickname ?? "" : seedName)
                        .font(.title3.weight(.bold))
                    if let douyinId = profile?.douyinId,
                       !douyinId.isEmpty {
                        Text("抖音号：\(douyinId)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    toggleFollow()
                } label: {
                    Text(following ? "已关注" : "关注")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(
                            following ? .primary : .white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 8)
                        .background(
                            following
                                ? Color.secondary.opacity(0.18)
                                : Color.red,
                            in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(followBusy)
            }
            .padding(.horizontal, 16)
            if let bio = profile?.bio, !bio.isEmpty {
                Text(bio)
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
            }
            HStack(spacing: 28) {
                stat(profile?.likeCount ?? 0, "获赞")
                stat(profile?.followingCount ?? 0, "关注")
                stat(profile?.followerCount ?? 0, "粉丝")
                stat(profile?.workCount ?? 0, "作品")
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            Divider()
        }
    }

    private func stat(_ value: Int, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(ShortCount.text(value))
                .font(.headline)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var worksGrid: some View {
        Group {
            if loading, profile == nil {
                ProgressView()
                    .padding(.vertical, 40)
            } else if let works = profile?.works, !works.isEmpty {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: 2),
                        count: 3),
                    spacing: 2
                ) {
                    ForEach(works) { work in
                        NavigationLink {
                            DramaDetailView(
                                provider: provider, item: work)
                        } label: {
                            ZStack(alignment: .bottomLeading) {
                                Color.clear
                                    .aspectRatio(3 / 4,
                                                 contentMode: .fit)
                                    .overlay {
                                        CoverImageView(
                                            url: CoverURL.make(
                                                work.coverURL),
                                            maxPixelSize: 384)
                                    }
                                    .clipped()
                                HStack(spacing: 3) {
                                    Image(systemName: "heart.fill")
                                        .font(.system(size: 10))
                                    Text(ShortCount.text(
                                        work.likeCount))
                                        .font(.caption2.weight(
                                            .semibold))
                                }
                                .foregroundStyle(.white)
                                .shadow(radius: 3)
                                .padding(6)
                            }
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if work.id == works.last?.id {
                                Task { await loadMore() }
                            }
                        }
                    }
                }
                if loadingMore {
                    ProgressView().padding(.vertical, 12)
                }
            } else {
                Text("暂无作品")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 40)
            }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        guard !secUid.isEmpty,
              let data = await provider.authorProfile(
                secUid: secUid, uid: uid
              ) else { return }
        var deduped = data
        var seen = Set<String>()
        deduped.works = data.works.filter {
            seen.insert($0.id).inserted
        }
        profile = deduped
        // 空 profile（源没拿到）不覆盖关注状态
        if !data.nickname.isEmpty || !data.works.isEmpty {
            following = data.followingAuthor
            onFollowingChange(following)
        }
    }

    private func loadMore() async {
        guard let current = profile, current.hasMore,
              !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        guard let page = await provider.authorProfile(
            secUid: secUid, uid: uid, cursor: current.cursor
        ) else { return }
        var merged = current
        var seen = Set(merged.works.map(\.id))
        merged.works += page.works.filter {
            seen.insert($0.id).inserted
        }
        merged.hasMore = page.hasMore
            && page.cursor != current.cursor
        merged.cursor = page.cursor
        profile = merged
    }

    private func toggleFollow() {
        guard !followBusy else { return }
        followBusy = true
        let target = !following
        following = target
        Haptics.tap()
        Task {
            let data = await provider.followAuthor(
                secUid: secUid, uid: uid, follow: target)
            followBusy = false
            if let data, JSON.dictBool(data["ok"]) {
                if data["followingAuthor"] != nil {
                    following = JSON.dictBool(
                        data["followingAuthor"])
                }
                onFollowingChange(following)
                Haptics.success()
            } else {
                following = !target
                Haptics.error()
            }
        }
    }
}
