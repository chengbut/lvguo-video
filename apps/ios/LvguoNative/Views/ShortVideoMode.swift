import SwiftUI
import UIKit

/// 短视频模式呈现层（抖音 1.0.13，评论 1.0.15 预取契约）：与短剧严格
/// 区分——短视频不带红心/收藏/分享、不带集数，
/// 右侧只留头像关注 + 评论，底部作者文案、半屏
/// 评论、作者个人页全屏。动作经 provider
/// accountEntry 交模块，失败/未登录只呈现模块回
/// 的 message，不合成状态。短剧的选集/追剧/收藏
/// 只在短剧详情与推荐流胶囊里，不进短视频。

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

/// 右侧栏 + 底部作者文案（叠在推荐流条目上）。
/// 只留头像关注 + 评论（红心/收藏/分享已删）；
/// 关注状态初值取条目字段，点按乐观翻转、模块
/// 回包校准；needLogin/失败回滚并提示模块文案
struct ShortVideoOverlay: View {
    let item: DramaItem
    let provider: ModuleProvider
    let bottomInset: CGFloat
    /// 是否当前条：只有当前条稳定后才后台预取
    /// 评论，邻条预挂载不预取、不抢播放与 JS 池
    var isActive: Bool = true
    /// 作者页打开/关闭通知格子暂停/续播，防详情双声
    var onAuthorSheetChange: (Bool) -> Void = { _ in }

    /// 关注状态进程缓存：按作者键（secUid/uid），
    /// 格子回收重建、同作者另一条视频都恢复同一
    /// 关注态，不 revert 成条目旧值
    private static var followingCache: [String: Bool] = [:]
    private var followingCacheKey: String {
        if !item.authorSecUid.isEmpty { return item.authorSecUid }
        if !item.authorUid.isEmpty { return item.authorUid }
        return item.id
    }

    @State private var following: Bool
    /// 当前作者键的活值：Task 闭包捕获的是旧 struct
    /// 副本、item 不随格子复用更新，落地对号必须读
    /// 这个 @State（onChange 时更新），不能读闭包里
    /// 的 followingCacheKey（永远等于发起时的键）
    @State private var liveFollowingCacheKey: String
    /// 关注请求在飞期间格子复用到新作者时延后的
    /// 同步值，落地时补写，防新作者顶着旧乐观态
    @State private var deferredFollowing: Bool?
    /// 评论总数回填：条目 commentCount 缺失为 0 时，
    /// 评论抽屉拉到 total 后回填右侧栏，不再显假 0
    @State private var commentTotal: Int?
    @State private var showComments = false
    @State private var showAuthor = false
    @State private var notice: String?
    /// 提示代次：新提示顶旧提示时旧收起任务不许
    /// 提前清掉新提示
    @State private var noticeGeneration = 0
    @State private var busy: Set<String> = []

    init(item: DramaItem, provider: ModuleProvider,
         bottomInset: CGFloat, isActive: Bool = true,
         onAuthorSheetChange: @escaping (Bool) -> Void = { _ in }) {
        self.item = item
        self.provider = provider
        self.bottomInset = bottomInset
        self.isActive = isActive
        self.onAuthorSheetChange = onAuthorSheetChange
        let cacheKey = !item.authorSecUid.isEmpty
            ? item.authorSecUid
            : (!item.authorUid.isEmpty ? item.authorUid : item.id)
        _following = State(
            initialValue: Self.followingCache[cacheKey]
                ?? item.followingAuthor)
        _liveFollowingCacheKey = State(initialValue: cacheKey)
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
            // 短视频无剧名/集数胶囊，文案列直接落
            // 到底栏上方
            .padding(.bottom, bottomInset + 16)
            .allowsHitTesting(false)

            // 右侧栏：只留头像+关注 / 评论
            VStack(spacing: 18) {
                Spacer()
                VStack(spacing: 2) {
                    Button {
                        Haptics.tap()
                        // secUid 空作者页拉不到资料，
                        // 不假开永远加载中的页面
                        if item.authorSecUid.isEmpty {
                            showNotice("作者主页暂不可用")
                        } else {
                            showAuthor = true
                        }
                    } label: {
                        ShortAvatarView(url: item.authorAvatar)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("作者主页")
                    // busy 时保留按钮转圈、成功再消失：
                    // 旧版乐观 following=true 立刻消失，
                    // 转圈永远看不见、失败又闪回
                    if !following || busy.contains("follow") {
                        Button {
                            toggleFollow()
                        } label: {
                            Group {
                                if busy.contains("follow") {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .tint(.white)
                                } else {
                                    Image(systemName: "plus")
                                        .font(.system(
                                            size: 13,
                                            weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .frame(width: 20, height: 20)
                            .background(.red, in: Circle())
                            // 视觉圆 20 贴头像下沿，44
                            // 热区向下扩（顶对齐）：只盖
                            // 头像最下沿一条，不盖下半，
                            // 头像点按不被关注钮吃掉
                            .frame(width: 44, height: 44,
                                   alignment: .top)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy.contains("follow"))
                        .offset(y: -12)
                        .accessibilityLabel("关注作者")
                    }
                }
                railButton(
                    icon: "bubble.right.fill", tint: .white,
                    count: commentTotal ?? item.commentCount,
                    label: "评论"
                ) {
                    Haptics.tap()
                    showComments = true
                }
            }
            .padding(.trailing, 10)
            .padding(.bottom, bottomInset + 16)

            if let notice {
                Text(notice)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        .black.opacity(0.65), in: Capsule())
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, bottomInset + 110)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        // 当前条稳定 1 秒后后台预取首屏评论：首帧/
        // 起播优先，快速滑过任务随 isActive 翻转
        // 取消不发请求；节流去重/单飞/verify 冷却
        // 全在 provider，打开评论零等待命中缓存
        .task(id: isActive
            ? "prefetch|\(item.awemeId)|\(item.sourceId)"
            : "idle") {
            guard isActive, !showComments else { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, isActive,
                  !showComments else { return }
            if let total = await provider
                .prefetchShortComments(item: item) {
                commentTotal = total
            }
        }
        .onChange(of: following) { _, value in
            Self.followingCache[followingCacheKey] = value
        }
        // 格子复用到新条目/同作者状态变化时同步，
        // 关注请求在飞（乐观翻转）不覆盖本地状态
        .onChange(of: followingCacheKey) { _, key in
            liveFollowingCacheKey = key
            if busy.contains("follow") {
                // 在飞不覆盖乐观态，先记延后同步值，
                // toggleFollow 落地时补写
                deferredFollowing = Self.followingCache[key]
                    ?? item.followingAuthor
                return
            }
            deferredFollowing = nil
            following = Self.followingCache[key]
                ?? item.followingAuthor
        }
        .onChange(of: item.followingAuthor) { _, value in
            guard !busy.contains("follow"),
                  Self.followingCache[followingCacheKey]
                    == nil else { return }
            following = value
        }
        .onChange(of: showAuthor) { _, open in
            onAuthorSheetChange(open)
        }
        .sheet(isPresented: $showComments) {
            ShortCommentsSheet(
                item: item, provider: provider,
                onTotal: { commentTotal = $0 })
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        // 作者页全屏（详情全屏、导航透明，见
        // AuthorProfileSheet 自带关闭钮）
        .fullScreenCover(isPresented: $showAuthor) {
            AuthorProfileSheet(
                provider: provider,
                secUid: item.authorSecUid,
                uid: item.authorUid,
                seedName: item.author,
                seedAvatar: item.authorAvatar,
                seedFollowing: following,
                onFollowingChange: { following = $0 }
            )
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
        noticeGeneration += 1
        let generation = noticeGeneration
        withAnimation(GlassAnim.fade) { notice = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            // 代次不对 = 已有新提示顶上，旧收起不许
            // 提前清掉新提示
            guard generation == noticeGeneration else { return }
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

    private func toggleFollow() {
        guard !busy.contains("follow") else { return }
        guard !item.authorSecUid.isEmpty
                || !item.authorUid.isEmpty else {
            showNotice("作者信息不完整，无法关注")
            return
        }
        busy.insert("follow")
        // 捕获发起时的作者键：请求在飞期间格子可能
        // 复用到别的作者，落地时键不一致只写缓存、
        // 不写当前 following 状态，防串作者
        let capturedKey = followingCacheKey
        // 不乐观置 following：按钮保留转圈，
        // 成功校准后才消失（见上方呈现条件）
        Haptics.tap()
        Task {
            let data = await provider.followAuthor(
                secUid: item.authorSecUid, uid: item.authorUid,
                follow: true)
            busy.remove("follow")
            // 落地校准：键一致才写 following 状态（经
            // onChange 同步进缓存）；键不一致只把结果
            // 写进发起作者的缓存，当前条目状态不动，
            // 失败提示也不串到新作者条目上
            let stillSameAuthor =
                capturedKey == liveFollowingCacheKey
            if let data, JSON.dictBool(data["ok"]) {
                let confirmed = data["followingAuthor"] != nil
                    ? JSON.dictBool(data["followingAuthor"])
                    : true
                Self.followingCache[capturedKey] = confirmed
                if stillSameAuthor {
                    deferredFollowing = nil
                    following = confirmed
                    Haptics.success()
                } else if let deferredFollowing {
                    // 结果只进发起作者缓存；当前 following
                    // 补写复用时延后的新作者同步值
                    self.deferredFollowing = nil
                    following = deferredFollowing
                }
            } else if stillSameAuthor {
                deferredFollowing = nil
                applyResult(data, rollback: {
                    following = false
                }, confirm: { data in
                    if data["followingAuthor"] != nil {
                        following = JSON.dictBool(
                            data["followingAuthor"])
                    }
                })
            } else {
                // 已复用到别的作者：发起作者回滚只进
                // 缓存，不提示；当前 following 补写延后
                // 的新作者同步值
                Self.followingCache[capturedKey] = false
                if let deferredFollowing {
                    self.deferredFollowing = nil
                    following = deferredFollowing
                }
            }
        }
    }
}

/// 半屏评论：分页 + 楼中楼展开 + 发表/回复。
/// 未登录只读，发表回 needLogin 呈现模块文案
struct ShortCommentsSheet: View {
    let item: DramaItem
    let provider: ModuleProvider
    var onTotal: (Int) -> Void = { _ in }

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
    /// 楼中楼展开失败就地提示（按顶层评论 id），
    /// 不再只在输入框上方闪一条远处文案
    @State private var repliesError: [String: String] = [:]
    /// 分页加载失败：列表底部就地重试钮
    @State private var pageFailed = false
    /// 评论作者主页目标（头像/昵称点按）
    @State private var profileTarget: ShortCommentItem?
    @FocusState private var inputFocused: Bool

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
                        if let error = repliesError[comment.id] {
                            HStack(spacing: 8) {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                Button("重试") {
                                    Task {
                                        await loadReplies(comment)
                                    }
                                }
                                .font(.caption.weight(.semibold))
                                .frame(minWidth: 44,
                                       minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .padding(.leading, 44)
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
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                                .padding(.leading, 44)
                                .disabled(repliesLoading
                                    .contains(comment.id))
                            }
                        }
                    }
                    if loading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    // 常驻页脚续拉：尾条 onAppear 没
                    // 触发（条数少/布局未滚）时也能
                    // 手动加载更多，不停死
                    if hasMore, !loading, !comments.isEmpty {
                        Button("加载更多评论") {
                            Task { await loadMore() }
                        }
                        .font(.footnote.weight(.medium))
                        .frame(maxWidth: .infinity,
                               minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    if pageFailed, !loading {
                        Button("加载失败，点击重试") {
                            pageFailed = false
                            hasMore = true
                            Task { await loadMore() }
                        }
                        .font(.footnote.weight(.medium))
                        .frame(maxWidth: .infinity,
                               minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
                .padding(16)
            }
            Divider()
            // needVerify/发表失败等提示贴输入框上方：
            // 评论非空时也看得见（旧版只在空态显示，
            // 发表失败等于没提示）；只提示不自动重试
            if let message, !comments.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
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
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            HStack(spacing: 10) {
                TextField("说点什么…", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .focused($inputFocused)
                    .onSubmit { post() }
                Button {
                    post()
                } label: {
                    if posting {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("发送中")
                        }
                    } else {
                        Text("发送")
                    }
                }
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(posting || input
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                        .isEmpty)
            }
            .padding(12)
        }
        .task { await loadMore() }
        .fullScreenCover(item: $profileTarget) { target in
            AuthorProfileSheet(
                provider: provider,
                secUid: target.authorSecUid,
                uid: target.authorUid,
                seedName: target.nickname,
                seedAvatar: target.avatar,
                seedFollowing: false)
        }
    }

    private func openProfile(_ comment: ShortCommentItem) {
        // secUid 空拉不到作者资料，给提示不假开
        guard !comment.authorSecUid.isEmpty else {
            message = "该用户主页暂不可用"
            return
        }
        Haptics.tap()
        profileTarget = comment
    }

    private func commentRow(
        _ comment: ShortCommentItem, isReply: Bool,
        parentId: String
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                openProfile(comment)
            } label: {
                ShortAvatarView(
                    url: comment.avatar,
                    size: isReply ? 28 : 36)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看作者主页")
            VStack(alignment: .leading, spacing: 3) {
                Button {
                    openProfile(comment)
                } label: {
                    Text(comment.nickname.isEmpty
                        ? "抖音用户" : comment.nickname)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 44,
                               alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if !comment.replyToName.isEmpty {
                    Text("回复 @\(comment.replyToName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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
                        inputFocused = true
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    if !isReply, comment.replyCount > 0,
                       replies[comment.id] == nil {
                        Button(repliesLoading.contains(comment.id)
                            ? "加载中…"
                            : "展开 \(comment.replyCount) 条回复") {
                            Task { await loadReplies(comment) }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .disabled(repliesLoading
                            .contains(comment.id))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            // 评论点赞数（1.0.15 likeCount/liked）：
            // 右列红心+计数只呈现，宿主无评论点赞
            // 动作不做假按钮；timeText 在左列元信息行
            VStack(spacing: 2) {
                Image(systemName: comment.liked
                    ? "heart.fill" : "heart")
                    .font(.system(size: 15))
                    .foregroundStyle(comment.liked
                        ? Color.red : Color.secondary)
                Text(ShortCount.text(comment.likeCount))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 36)
            .accessibilityLabel(
                "点赞 \(comment.likeCount)")
        }
    }

    /// 首屏零等待：预取缓存命中直接上屏不转圈；
    /// 预取在飞短等落地不并发第二请求；都没命中
    /// 才直拉（源内 60 秒缓存仍可能零请求命中）
    private func loadMore() async {
        guard hasMore, !loading else { return }
        if comments.isEmpty, cursor == 0 {
            if let page = provider
                .prefetchedShortComments(item: item) {
                applyPage(page)
                return
            }
            loading = true
            await provider
                .waitForShortCommentPrefetch(item: item)
            if let page = provider
                .prefetchedShortComments(item: item) {
                loading = false
                applyPage(page)
                return
            }
        } else {
            loading = true
        }
        defer { loading = false }
        guard let page = await provider.shortComments(
            item: item, cursor: cursor
        ) else {
            message = "评论加载失败，请稍后重试"
            hasMore = false
            pageFailed = true
            return
        }
        applyPage(page)
    }

    private func applyPage(
        _ page: ModuleProvider.ShortCommentPage
    ) {
        var seen = Set(comments.map(\.id))
        comments += page.items.filter {
            seen.insert($0.id).inserted
        }
        // total 以源为准（含真 0 回填右侧栏）；
        // 有条目却 total 缺失的旧回包不摆假 0
        if page.total > 0 || page.items.isEmpty {
            total = page.total
            onTotal(page.total)
        }
        if page.needVerify {
            // 风控冷却：停分页、只提示模块文案，
            // 不自动重试（重开评论由用户手动触发，
            // 源冷却期内零请求回 stale/提示）
            hasMore = false
            pageFailed = true
            message = page.message.isEmpty
                ? "抖音要求验证，评论暂停加载，请稍后再试"
                : page.message
            return
        }
        if !page.ok {
            hasMore = false
            pageFailed = true
            if !page.message.isEmpty {
                message = page.message
            } else if comments.isEmpty {
                message = page.needLogin
                    ? "请先登录后查看评论"
                    : "评论加载失败，请稍后重试"
            }
            return
        }
        hasMore = page.hasMore && page.cursor != cursor
        cursor = page.cursor
        pageFailed = false
        if comments.isEmpty {
            message = page.message.isEmpty
                ? "暂无评论，来抢沙发吧" : page.message
        } else if message != nil {
            message = nil
        }
    }

    private func loadReplies(_ comment: ShortCommentItem) async {
        guard !repliesLoading.contains(comment.id) else { return }
        repliesLoading.insert(comment.id)
        repliesError[comment.id] = nil
        defer { repliesLoading.remove(comment.id) }
        let cursor = repliesCursor[comment.id] ?? 0
        guard let page = await provider.shortComments(
            item: item, cursor: cursor, replyId: comment.id
        ) else {
            // 失败就地提示+重试，不造空列表遮住展开钮
            repliesHasMore.remove(comment.id)
            repliesError[comment.id] =
                "回复加载失败，请稍后重试"
            return
        }
        if page.needVerify || !page.ok {
            // needVerify 只提示不自动重试；未展开过
            // 的保留展开钮，用户手动再点才再请求
            repliesHasMore.remove(comment.id)
            repliesError[comment.id] = page.message.isEmpty
                ? (page.needVerify
                    ? "抖音要求验证，评论暂停加载，请稍后再试"
                    : "回复加载失败，请稍后重试")
                : page.message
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
            let parentId = replyParentId
            let result = await provider.shortCommentPost(
                item: item, text: text,
                replyId: parentId,
                replyToId: target != nil
                    && target?.id != parentId
                    ? target?.id ?? "" : "")
            posting = false
            guard let result, result.ok else {
                // needVerify/needLogin/业务拒绝：只
                // 提示模块文案、保留输入，绝不自动
                // 重发（防重复发表/加剧风控）
                Haptics.error()
                let fallback = result?.needVerify == true
                    ? "抖音要求验证，评论暂停加载，请稍后再试"
                    : (result?.needLogin == true
                        ? "请先登录抖音"
                        : "评论未发送，请稍后重试")
                message = result?.message.isEmpty == false
                    ? result!.message : fallback
                return
            }
            Haptics.success()
            input = ""
            replyTarget = nil
            replyParentId = ""
            message = nil
            guard let posted = result.item else {
                // 成功但源没回 item 才回落重拉
                if !parentId.isEmpty,
                   let parent = comments.first(
                    where: { $0.id == parentId }) {
                    replies[parentId] = nil
                    repliesCursor[parentId] = nil
                    repliesHasMore.remove(parentId)
                    await loadReplies(parent)
                } else {
                    comments = []
                    cursor = 0
                    hasMore = true
                    await loadMore()
                }
                return
            }
            // 正式 item 直接上屏，不整表重拉：
            // 顶层插首位、楼中楼追加尾部，按 id
            // 去重（源 3 秒同文案去重回 throttled
            // 时不重复插入、不重复计数）
            var countDelta = false
            if !parentId.isEmpty {
                if replies[parentId] != nil {
                    if !replies[parentId]!.contains(
                        where: { $0.id == posted.id }) {
                        replies[parentId]!.append(posted)
                        countDelta = true
                    }
                } else {
                    // 楼中楼未展开：不造假列表遮住
                    // 其余回复，只涨回复数/总数，
                    // 展开时源已清缓存拉到新回复
                    countDelta = true
                }
                if countDelta, !result.throttled,
                   let index = comments.firstIndex(
                    where: { $0.id == parentId }) {
                    comments[index].replyCount += 1
                }
            } else if !comments.contains(
                where: { $0.id == posted.id }) {
                comments.insert(posted, at: 0)
                countDelta = true
            }
            if countDelta, !result.throttled, total > 0 {
                total += 1
                onTotal(total)
            }
        }
    }
}

/// 作者个人页（全屏、导航透明）：封面/头像/获赞/
/// 关注/粉丝/简介/抖音号 + 关注按钮 + 作品网格
/// 分页，点作品进全屏详情（无集数/选集）
struct AuthorProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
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
    /// 用户已操作关注：资料 load 迟到落地不许
    /// 覆盖用户刚点的 following
    @State private var followTouched = false
    /// 作品分页失败：页脚就地重试
    @State private var loadMoreFailed = false
    /// 资料加载失败（空 secUid/回包空）：
    /// 不再永远「加载中」，给文案+重试
    @State private var loadFailed = false
    @State private var notice: String?
    /// 提示代次：同 ShortVideoOverlay，防旧收起
    /// 任务提前清新提示
    @State private var noticeGeneration = 0
    /// 点作品的全屏详情目标（短视频详情，不走
    /// 短剧选集页的 push）
    @State private var selectedWork: DramaItem?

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
        // 全屏 + 导航透明：不套 NavigationStack 的
        // 不透明导航栏，封面出血到顶，关闭钮悬浮
        ZStack(alignment: .topLeading) {
            ScrollView {
                VStack(spacing: 0) {
                    header
                    worksGrid
                }
            }
            .ignoresSafeArea(edges: .top)
            Button {
                Haptics.tap()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(.black.opacity(0.35), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 11)
            .accessibilityLabel("关闭作者主页")
        }
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        .black.opacity(0.65), in: Capsule())
                    .padding(.bottom, 36)
                    .allowsHitTesting(false)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        // 作者页全屏左滑返回（181 合并核验）：
        // 短视频/关注粉丝列表两处 cover 共用本页
        .coverSwipeBack()
        .fullScreenCover(item: $selectedWork) { work in
            NavigationStack {
                DramaDetailView(
                    provider: provider, item: work,
                    shortVideoDetail: true,
                    onClose: { selectedWork = nil })
            }
            .coverSwipeBack()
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
                    HStack(spacing: 6) {
                        if followBusy {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        Text(following ? "已关注" : "关注")
                    }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(
                            following ? Color.primary : Color.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 8)
                        .background(
                            following
                                ? Color.secondary.opacity(0.18)
                                : Color.red,
                            in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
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
            // profile 未到不摆假 0（真机截图四格全 0）
            if let profile {
                HStack(spacing: 28) {
                    stat(profile.likeCount, "获赞")
                    stat(profile.followingCount, "关注")
                    stat(profile.followerCount, "粉丝")
                    stat(profile.workCount, "作品")
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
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
                        Button {
                            Haptics.tap()
                            selectedWork = work
                        } label: {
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
                                .contentShape(Rectangle())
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
                } else if profile?.hasMore == true {
                    // 常驻页脚续拉/重试：尾格 onAppear
                    // 没触发时也能手动拉，不停死
                    Button(loadMoreFailed
                        ? "加载失败，点击重试" : "加载更多作品") {
                        Task { await loadMore() }
                    }
                    .font(.footnote.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
            } else if loadFailed {
                VStack(spacing: 10) {
                    Text("作者资料加载失败，请稍后重试")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("重试") {
                        Task { await load() }
                    }
                    .font(.footnote.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .padding(.vertical, 32)
            } else {
                Text(profile == nil ? "作者资料加载中…" : "暂无作品")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 40)
            }
        }
    }

    private func load() async {
        loading = true
        loadFailed = false
        defer { loading = false }
        guard !secUid.isEmpty else {
            loadFailed = true
            return
        }
        guard let data = await provider.authorProfile(
                secUid: secUid, uid: uid
              ) else {
            loadFailed = true
            return
        }
        var deduped = data
        var seen = Set<String>()
        deduped.works = data.works.filter {
            seen.insert($0.id).inserted
        }
        profile = deduped
        // 空 profile（源没拿到）不覆盖关注状态；
        // 用户已操作/操作在途时迟到资料也不覆盖
        if (!data.nickname.isEmpty || !data.works.isEmpty),
           !followBusy, !followTouched {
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
        ) else {
            loadMoreFailed = true
            showNotice("作品加载失败，请稍后重试")
            return
        }
        loadMoreFailed = false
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

    private func showNotice(_ text: String) {
        noticeGeneration += 1
        let generation = noticeGeneration
        withAnimation(GlassAnim.fade) { notice = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            // 代次不对 = 已有新提示顶上，旧收起不许
            // 提前清掉新提示
            guard generation == noticeGeneration else { return }
            withAnimation(GlassAnim.fade) { notice = nil }
        }
    }

    private func toggleFollow() {
        guard !followBusy else { return }
        followBusy = true
        followTouched = true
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
                let message = data.map {
                    JSON.dictString($0["message"])
                } ?? ""
                showNotice(message.isEmpty
                    ? "操作未生效，请稍后重试" : message)
                Haptics.error()
            }
        }
    }
}
