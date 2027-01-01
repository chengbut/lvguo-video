import SwiftUI
import UIKit
import CryptoKit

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

/// 详情页全屏呈现单值（继续播放无反应修复）：
/// 播放页与网页播放共用一个 fullScreenCover。
/// 同一视图挂两个 fullScreenCover 时 SwiftUI
/// 只认一个呈现位，后挂的网页播放会顶掉先挂
/// 的播放页——点继续播放状态写了、封面不弹，
/// 用户看到的就是「和没点一样」。合并成单值
/// 枚举后呈现位只有一个，两种目标都必弹
private enum DetailLaunch: Identifiable {
    case player(PlayerLaunch)
    case web(WebPlaybackTarget)

    var id: UUID {
        switch self {
        case .player(let launch): return launch.id
        case .web(let target): return target.id
        }
    }
}

/// 详情新鲜度/在途守门（181）：同剧 120 秒内
/// 重进详情只用缓存不全量重拉（旧版每次进页
/// 都 provider.detail 全量拉，慢且抢模块池）；
/// 在途同键不并发第二路（旧版第二路递增代次
/// 把第一路结果作废，两路都白拉）。重试/空集
/// 数走 force 绕过新鲜度
@MainActor
private enum DetailLoadGate {
    static var loadedAt: [String: Date] = [:]
    static var inFlight: Set<String> = []
    static func isFresh(_ key: String) -> Bool {
        guard let at = loadedAt[key] else { return false }
        return Date().timeIntervalSince(at) < 120
    }
}

/// 共用源画质详情缓存（1.0.2）：同源同剧
/// 的搜索命中+详情集表缓存 10 分钟，切集
/// 只剩 resolveMedia 一步，面板后台补齐
/// 不再每集串行重查搜索+详情
private final class SharedQualityDetailCache {
    static let shared = SharedQualityDetailCache()
    private let lock = NSLock()
    private var entries: [String: (Date, DramaItem, [ChapterItem])] = [:]
    func get(_ key: String) -> (DramaItem, [ChapterItem])? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries[key],
              Date().timeIntervalSince(entry.0) <= 600
        else { return nil }
        return (entry.1, entry.2)
    }
    func set(_ key: String, _ drama: DramaItem,
             _ chapters: [ChapterItem]) {
        lock.lock(); defer { lock.unlock() }
        entries[key] = (Date(), drama, chapters)
    }
}

struct DramaDetailView: View {
    let provider: ModuleProvider
    let item: DramaItem
    /// 短视频详情（与短剧严格区分）：全屏呈现、
    /// 导航透明、无集数/选季/选集/下载选集/收藏
    /// 星标，只留标题简介 + 播放；关注只在
    /// 短视频右侧栏与作者页
    var shortVideoDetail: Bool = false
    /// 全屏呈现时的关闭动作（短视频详情自带
    /// 关闭钮，导航栏透明隐藏）
    var onClose: (() -> Void)? = nil
    /// 进详情 zoom 共享动效（161）：首页海报/
    /// 网格传入命名空间与源 id，其余入口为空
    var zoomNamespace: Namespace.ID? = nil
    var zoomSourceID: String? = nil

    @Environment(\.dismiss) private var dismiss

    @EnvironmentObject private var moduleStore: ModuleStore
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
    /// resolvingIndex 的开始时刻：取址/下载入队
    /// 挂死时防连点守卫会把所有播放按钮永久
    /// 锁死且无任何提示（继续播放无反应嫌疑
    /// 之一）；超过 60 秒视为卡死，点播时自愈
    /// 清掉再走，不让用户对着死按钮干点
    @State private var resolvingSince: Date?
    /// 全屏呈现单值：播放页（修复轮 34 单值
    /// 启动）与内嵌网页播放（爱优腾）共用一个
    /// fullScreenCover，见 DetailLaunch 注释
    @State private var detailLaunch: DetailLaunch?
    /// 258 退出播放白屏：背景 drawingGroup 光栅层被全屏播放盖住后不重绘，关页 bump 强制重建背景
    @State private var coverRefreshToken = 0
    /// 最近一次网页播放目标：关页时若源标记需重登，
    /// 把页内新登录会话回传源（onDismiss 时
    /// detailLaunch 已置空，靠这里留一份）
    @State private var lastWebTarget: WebPlaybackTarget?
    /// 入口预热去重（2.2.3）：已预热的首集键（条目
    /// id|集下标），同键只热一次；切季换条目后键变
    /// 化，会对新首集再热一次
    @State private var warmedStartKey: String?
    /// 入口预热取址任务与完成时刻：点播同一集直接
    /// 复用/等待同一任务，不再重复 resolveMedia
    /// （旧版预热结果丢弃、点播冷起再取一遍，抖音
    /// 取址慢时等于等两遍）。180 秒内有效，签名
    /// 地址过期风险内；超时按正常取址
    @State private var warmedTask: Task<PlaybackRequest?, Never>?
    @State private var warmedAt: Date?
    @State private var downloadMode = false
    /// 共用源补来的演员照片（build270）
    @State private var supplementedActorPhotos:
        [String: String] = [:]
    /// build272 本页已完整查过一轮的演员名
    /// （归一化键）：详情晚到演员表变长时补图
    /// 任务重跑，只查新演员，不重复打共用源/
    /// 外部适配查已查无果的人
    @State private var actorPhotoAttempted:
        Set<String> = []
    /// 1.0.8 本源没给演职姓名时, 同剧已选源
    /// 补来的姓名 (只补姓名+头像, 不合并历史/
    /// 收藏); 补不到整行不出现, 不造假
    @State private var supplementedActorNames:
        [String] = []
    /// 1.0.8 已向已选源查过姓名的剧 (条目 id|
    /// 归一标题): 查无果不重复打源
    @State private var castNameSupplementAttempted:
        Set<String> = []
    @State private var selectedGroup = 0
    @State private var errorExpanded = false
    /// 多季合并（修复轮 30）：在详情页内切季时替换的
    /// 当前条目；nil = 用打开本页时传入的 item
    @State private var currentItem: DramaItem?
    /// 同系列各季（按季号排序，含当前季）；不足两季
    /// 时为空，选季行不出现
    @State private var seasons: [(season: Int, label: String, entry: DramaItem)] = []
    @State private var seasonLookupDone = false
    /// 用户手动选过集数组/章节季：之后详情刷新
    /// 到集不再 align 覆盖用户选择（切季复位）
    @State private var manualSeasonSelection = false
    /// 单条目内章节 season 分组当前选中（对齐安卓
    /// 330：与跨条目各季整合到同一「选季」一行，
    /// 点章节季筛集、点跨条目季换条目重拉）
    @State private var chapterSeason = ""
    /// 详情请求代次：切季连点时旧季 detail 后到不许
    /// 覆盖新季选集（旧版无守门，慢响应回来页面顶着
    /// 新季标题播旧季集数）
    @State private var detailGeneration = 0
    /// 模块 coverAddress 解析出的封面地址（声明 cover
    /// 能力的模块）：异步取、取到才换，取不到/失败
    /// 一律回退条目内联 cover，不阻塞首屏
    @State private var resolvedCoverURL: String?
    /// toast 序号：同文案连点也要重新触发呈现
    /// 与自动消失计时，靠序号变化驱动
    @State private var messageSeq = 0
    /// 取址在途代次 token：endResolving 只比
    /// index 时，旧任务迟到收尾会清掉同集新一
    /// 次的在途标记，token 对号才清
    @State private var resolvingToken = 0
    /// 剧情展开（161 参考布局）
    @State private var descExpanded = false
    /// 选集全部/正序倒序（161 参考布局）
    @State private var showAllEpisodes = false
    @State private var episodeReversed = false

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
        if merged.backdropURL.isEmpty {
            merged.backdropURL = activeItem.backdropURL
        }
        if merged.title.isEmpty { merged.title = activeItem.title }
        if merged.totalEpisodes <= 0 { merged.totalEpisodes = activeItem.totalEpisodes }
        if merged.desc.isEmpty { merged.desc = activeItem.desc }
        if merged.sourceId.isEmpty { merged.sourceId = activeItem.sourceId }
        if merged.year.isEmpty { merged.year = activeItem.year }
        if merged.typeName.isEmpty {
            merged.typeName = activeItem.typeName
        }
        if merged.durationText.isEmpty {
            merged.durationText = activeItem.durationText
        }
        if merged.ratingText.isEmpty {
            merged.ratingText = activeItem.ratingText
        }
        if merged.tags.isEmpty { merged.tags = activeItem.tags }
        // build272 演员/头像逐人合并，不再全有
        // 全无：旧版 detail 只要带了 1 张头像，
        // 列表条目带的其他演员头像整表被丢弃
        // （真机「演员只补到 1 个」主因之一）；
        // detail 演员顺序优先，列表独有演员补
        // 在后面，头像 detail 优先、列表补缺
        var seenActors = Set<String>()
        merged.actors = (merged.actors
            + activeItem.actors).filter {
                seenActors.insert(
                    Self.actorNameKey($0)).inserted
            }
        for (name, photo) in activeItem.actorPhotoURLs
        where merged.actorPhotoURLs[name] == nil {
            merged.actorPhotoURLs[name] = photo
        }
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
        // build262 共用口径：本源无条目时同键勾选
        // 源合并条目（进度已取最大）也可续播
        let drama = displayDrama
        return historyStore.bestProgressEntry(
            dramaId: drama.id, title: drama.title,
            source: drama.source.isEmpty
                ? provider.manifest.id : drama.source)
    }

    /// 是否已收藏（修复轮 27；build262 共用口径：
    /// 同键勾选源任一收藏即收藏）
    private var isFavorite: Bool {
        let drama = displayDrama
        return historyStore.isFavoriteShared(
            dramaId: drama.id, title: drama.title,
            source: drama.source.isEmpty
                ? provider.manifest.id : drama.source)
    }

    /// 底部 toast 统一入口：序号递增保证同文案
    /// 连点也重新呈现、重新计时（旧版同值赋值
    /// SwiftUI 视为无变化，提示纹丝不动）
    private func showMessage(_ text: String) {
        messageSeq += 1
        message = text
    }

    /// 收藏按目标值落（不 toggle）：异步回调同步
    /// 收藏时按源回的目标值 set，当前星标已是
    /// 目标值就不动，避免回调把星标翻反
    private func applyFavorite(drama: DramaItem, target: Bool) {
        let source = drama.source.isEmpty
            ? provider.manifest.id : drama.source
        if !target {
            // build262 取消收藏跨勾选源逐条摘标记+
            // 墓碑；本源无条目（只共用源收藏）也能
            // 清干净不回弹
            if let entry = historyStore.entry(
                forDramaId: drama.id) {
                historyStore.setFavorite(
                    dramaId: entry.dramaId, favorite: false)
            }
            historyStore.setFavoriteSharedByTitle(
                title: drama.title, source: source,
                favorite: false)
        } else if let entry = historyStore.entry(forDramaId: drama.id) {
            if entry.favorite != target {
                historyStore.setFavorite(
                    dramaId: entry.dramaId, favorite: target
                )
            }
        } else if target {
            var entry = StationHistoryEntry()
            entry.dramaId = drama.id
            entry.source = provider.manifest.id
            entry.sourceId = drama.sourceId
            entry.title = drama.title
            entry.coverURL = drama.coverURL
            entry.totalEpisodes = drama.totalEpisodes
            entry.platform = drama.platform
            entry.normalizeSourceId()
            entry.normalizePlatform()
            historyStore.favoriteEntry(entry)
        }
    }

    private func toggleFavorite() {
        Haptics.selection()
        // 先捕获当前条目再算目标值：星标只翻
        // 点按那一刻的剧，不受后续切季影响
        let drama = displayDrama
        let current = isFavorite
        applyFavorite(drama: drama, target: !current)
    }

    var body: some View {
        // displayDrama 只算一次往下传：旧版 header 内
        // 每处引用都重算合并、navigationTitle 再算一
        // 遍，body 每次重算付十来次结构体合并
        let drama = displayDrama
        // 选集派生只算一遍往下传（见 EpisodeDerived）：
        // 短视频详情无选集，不扫集表
        let derived = shortVideoDetail
            ? EpisodeDerived() : makeEpisodeDerived()
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // 沉浸大图头（161 参考布局）：整宽出血，
                // 其余内容左右留白
                header(drama: drama)
                VStack(alignment: .leading, spacing: 12) {
                if !shortVideoDetail {
                    operationRow(drama: drama)
                }
                if !shortVideoDetail,
                   seasons.count >= 2
                    || derived.chapterSeasons.count > 1 {
                    seasonPicker(derived)
                }
                if let errorText {
                    errorNotice(errorText)
                }
                // build271 老板定：演职在选集上方，
                // 资料在选集下面（270 挪错了）
                if !shortVideoDetail {
                    castRow(drama: drama)
                }
                // message 不再内嵌在滚动区顶部：用户
                // 在底部点继续播放被拦时提示出现在
                // 屏外上方，看起来就是没反应；改走
                // 底部悬浮 toast（见 overlay）
                if shortVideoDetail {
                    // 短视频无选集：集表只供底部播放
                    // 按钮取址，不呈现集数列表
                    EmptyView()
                } else if loading && chapters.isEmpty {
                    // 骨架→选集原位瞬切（同步安卓 390）：
                    // 旧版整组 30 颗玻璃格 0.22 秒交叉
                    // 淡入，逐帧重绘显卡顿；骨架与真格
                    // 同几何，瞬切不跳版
                    episodeSkeleton
                } else {
                    episodeList(derived)
                        .id(activeItem.id)
                }
                if !shortVideoDetail {
                    infoCard(drama: drama)
                }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }
            // 1.0.2 详情整体宽度约束屏幕内：
            // 任一子行（海报/演职/选集）都不许
            // 把滚动内容撑宽于屏，标题按钮不溢出
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            // build272 底部胶囊改悬浮 overlay
            // （见下），滚动内容底部留出胶囊高
            // 度，最后一块资料不被胶囊盖住；无
            // 胶囊时只留常规边距
            // 1.0.7 胶囊改悬浮 overlay(见下):
            // 内容底部留出胶囊高+边距, 最后一块
            // 资料能完整滚到胶囊上方不被盖住
            .padding(
                .bottom, chapters.isEmpty ? 16 : 96)
        }
        // build270 大图顶满：滚动区出血到屏顶，
        // 大图贴顶无空白带
        .ignoresSafeArea(.container, edges: .top)
        // 整页封面模糊染色背景（161 参考布局；
        // 181 轻量化）：旧组件 720px 图整页
        // blur60 + ultraThinMaterial 滚动逐帧
        // 重算掉帧；改 128px 降采样小图 blur28
        // 并 drawingGroup 光栅化一次，视觉同为
        // 封面染色，滚动不再付全屏模糊
        .background {
            ZStack {
                Color(.systemBackground)
                let cover = resolvedCoverURL
                    ?? drama.coverURL
                if !cover.isEmpty {
                    CoverImageView(
                        url: CoverURL.make(cover),
                        maxPixelSize: 128
                    )
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity)
                    // 1.0.7 最下方白块根因之一:
                    // blur 边缘采样到图外透明, 屏底
                    // 一条带透出白色系统底成白块;
                    // 先放大 1.3 倍再模糊, 模糊边缘
                    // 落在屏外, 底边只剩封面染色
                    .scaleEffect(1.3)
                    .blur(radius: 28)
                    .clipped()
                    .coverBlur(
                        source: provider.manifest.id,
                        explore: false)
                }
                // build272 最下方白块去掉：旧版
                // ultraThinMaterial 奶白层 + 渐变
                // 底端 systemBackground 0.72，页
                // 面越往下越白、底部成一整块白；
                // 改半透系统底色均匀压住模糊封面
                // 染色，渐变只轻压顶部、底端不再
                // 变白，整页同一种封面染色
                Color(.systemBackground).opacity(0.52)
                LinearGradient(
                    colors: [
                        Color.black.opacity(0.14),
                        Color.clear,
                    ],
                    startPoint: .top, endPoint: .bottom)
            }
            .ignoresSafeArea()
            .drawingGroup()
            .id(coverRefreshToken)
        }
        .zoomDestination(
            namespace: zoomNamespace, sourceID: zoomSourceID
        )
        .navigationTitle(shortVideoDetail ? "" : drama.title)
        .navigationBarTitleDisplayMode(.inline)
        // 短视频详情导航透明：隐藏导航栏与底，
        // 关闭走自带悬浮钮（见 overlay）
        // 沉浸详情（161）：导航栏隐藏，返回/更多
        // 走自带玻璃圆钮（见 overlay）；左滑返回
        // 手势不变
        .toolbar(.hidden, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .overlay(alignment: .top) {
            HStack {
                if shortVideoDetail, let onClose {
                    Button {
                        Haptics.tap()
                        onClose()
                    } label: {
                        GlassCircleLabel(
                            systemImage: "xmark", onDark: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭详情")
                } else if !shortVideoDetail {
                    Button {
                        Haptics.tap()
                        dismiss()
                    } label: {
                        GlassCircleLabel(
                            systemImage: "chevron.left",
                            onDark: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")
                }
                Spacer()
                if !shortVideoDetail {
                    Menu {
                        Button {
                            toggleFavorite()
                        } label: {
                            Label(
                                isFavorite ? "取消收藏" : "收藏",
                                systemImage: isFavorite
                                    ? "star.fill" : "star")
                        }
                        Button {
                            downloadMode.toggle()
                            if downloadMode {
                                showMessage(
                                    "下载模式：点一集就下载这一集")
                            } else {
                                message = nil
                            }
                        } label: {
                            Label(
                                downloadMode
                                    ? "完成下载选集" : "下载选集",
                                systemImage: "arrow.down.circle")
                        }
                    } label: {
                        GlassCircleLabel(
                            systemImage: "ellipsis", onDark: true)
                    }
                    .accessibilityLabel("更多")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }
        // 全屏 push（对齐 Flutter：详情页在壳外全屏呈现）：
        // 隐藏底部 tab bar，否则详情页底部胶囊会与 tab bar
        // 双层叠加（真机 1.2 截图实证）
        .toolbar(.hidden, for: .tabBar)
        // build272 最下方白块去掉：旧版
        // safeAreaInset 在 iOS 26 滚动边缘效
        // 应下于胶囊后铺一整条奶白带（271 贴
        // 物理底边也没去掉）；改悬浮 overlay，
        // 胶囊浮在封面染色背景上，胶囊外区域
        // 透出背景、滚动内容照常从胶囊后滑过，
        // 底部不再有白块。内容底部留白见上
        // 1.0.6 底部胶囊改 safeAreaInset：旧悬浮
        // overlay 恒盖住滚到屏底的选集/资料行
        // （老板真机图），inset 让滚动区自动让
        // 出胶囊高度，选集能完整滚到胶囊上方；
        // scrollEdgeEffectHidden 去掉 iOS26 在
        // inset 区铺的奶白滚动边缘带（272 白块）
        // 1.0.7 最下方白块根因之二(老板
        // 2027-01-01 仍报): safeAreaInset 区
        // 在 iOS 26 滚动边缘效应下于胶囊后铺
        // 一整条奶白带, scrollEdgeEffectHidden
        // 压不住; 回悬浮 overlay, 胶囊外透出
        // 封面染色背景, 底部不再有白块。选集
        // 被盖问题靠内容底部 96 留白解决(见
        // 上), 不再靠 inset 让位
        .overlay(alignment: .bottom) {
            if !chapters.isEmpty {
                bottomCapsule
            }
        }
        .task {
            // 236 身份预热提前到进详情：旧版只在
            // 进首页触发，从历史/搜索直达详情点集
            // 时预热没跑、播放前才串行注入（封顶
            // 6 秒）。store 内 5 分钟节流+在途去重，
            // 重复进详情不重复打源、不探活
            if provider.manifest.hasOffHostPlayback {
                moduleStore
                    .warmupCurrentModuleInBackground()
            }
            // 打开详情增量拉（159）：继续播放集数/
            // 进度以自有账号最新为准
            await OwnAccountStore.shared.pullIncremental(
                historyStore: historyStore)
            await loadDetail()
        }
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
        // 底部悬浮 toast：点播被拦（锁集/取址在途）
        // 的提示贴着底部胶囊上方出现，点哪看哪，
        // 3 秒自动消失；不挡触摸
        .overlay(alignment: .bottom) {
            if let message {
                notice(message, isError: false)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 84)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(GlassAnim.fade, value: message)
        .animation(GlassAnim.fade, value: messageSeq)
        // 计时按序号走：同文案连点序号变化会重
        // 启计时，不会被上一次的计时提前清掉
        .task(id: messageSeq) {
            guard message != nil else { return }
            let seq = messageSeq
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, seq == messageSeq else { return }
            message = nil
        }
        // 单个 fullScreenCover 呈现播放页/网页
        // 播放（双 cover 互相顶掉是继续播放无
        // 反应的主嫌疑，见 DetailLaunch）
        .fullScreenCover(
            item: $detailLaunch,
            onDismiss: {
                coverRefreshToken += 1
                DiaryStore.shared.add("退出播放回详情：背景强制重绘 token=\(coverRefreshToken)")
                reportWebSessionIfNeeded()
            }
        ) { launch in
            switch launch {
            case .player(let player):
                PlayerPage(
                    request: player.request,
                    session: player.session,
                    initialResolve: player.initialResolve
                )
            case .web(let target):
                WebPlaybackView(target: target)
            }
        }
    }

    /// 网页播放关页回传最新会话（171 长久登录）：
    /// 官方播放页会在页内刷新/轮换 cookie，正常播
    /// 放关页也要把最新 cookie 经 pullSession 交回
    /// 源存档并触发会话同步，否则源里存的永远是登
    /// 录那一刻的旧会话，过期即掉登录、其他端同步
    /// 到的也是旧的。只读本机持久化 cookie 库交回
    /// 源，不向平台发任何请求、不探活；cookie 串
    /// 指纹（哈希）与上次交付一致且非需重登时跳
    /// 过，不重复调用。交付成功才记指纹，失败下
    /// 次关页重试
    private func reportWebSessionIfNeeded() {
        guard let target = lastWebTarget,
              !target.accountId.isEmpty else { return }
        lastWebTarget = nil
        let provider = self.provider
        Task { @MainActor in
            let store = ModuleWebDataStore.store(
                for: target.moduleId)
            let all = await store.httpCookieStore.allCookies()
            let box = ModuleLoginSessionBox(
                moduleId: target.moduleId)
            box.accountId = target.accountId
            box.cookieDomains = target.cookieDomains
            box.update(all)
            let payload = box.payload
            let header = payload["cookie"] as? String ?? ""
            box.discard()
            guard !header.isEmpty else { return }
            // 已判失效的那组 cookie 别交回源复活
            // （SessionSync 死账，关键 cookie 换值自动放行）
            if SessionSyncCoordinator.shared
                .shouldSuppressWebSessionReport(
                    moduleId: target.moduleId,
                    platform: target.accountId,
                    cookieHeader: header) { return }
            let fingerprint = SHA256.hash(
                data: Data(header.utf8))
                .map { String(format: "%02x", $0) }
                .joined()
            let key = "webSessionReported:"
                + target.moduleId + ":" + target.accountId
            if !target.needsRelogin,
               UserDefaults.standard.string(forKey: key)
                   == fingerprint {
                return
            }
            let result = await provider.pullSession(
                payload: payload)
            // 仅真登录才记指纹（180）：pending
            // 不记，下次关页继续交回
            if (result?["loggedIn"] as? Bool) == true {
                UserDefaults.standard.set(
                    fingerprint, forKey: key)
            }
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
                    .frame(minWidth: 44, minHeight: 44,
                           alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            // 详情失败给重试入口：旧版只有错误文案，
            // 用户只能退出重进
            Button {
                Haptics.tap()
                Task { await loadDetail(force: true) }
            } label: {
                Text("重试")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular, in: Capsule())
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

    /// 沉浸大图头（161 参考布局）：封面整宽出血
    /// 压暗，标题/元信息胶囊/简介压图，播放大
    /// 胶囊在图内底部；收藏/下载移操作行，
    /// 作用与原按钮完全一致
    private func header(drama displayDrama: DramaItem) -> some View {
        // build271 老板定：详情海报一整张竖屏，
        // 竖版封面优先整宽贴顶（resolvedCoverURL
        // 是模块 cover 能力给的封面地址，优先级
        // 最高），没竖版才回落横版图
        let coverText = resolvedCoverURL
            ?? (displayDrama.coverURL.isEmpty
                ? displayDrama.backdropURL
                : displayDrama.coverURL)
        let paidCount = chapters.filter {
            !$0.paidBadge.isEmpty
        }.count
        // build272 真竖版海报完整显示（老板
        // 定）：头框按海报比例定形——竖版封面
        // 2:3（与网格缩略图同比例，缩略图完整
        // 详情同样完整）、只有横版图时 16:9；
        // 前景整张 .fit 不裁任何一边（旧版定高
        // 340 + .fill，390 宽竖版海报上下被裁
        // 掉近一半）。实际图比例与框不完全一致
        // 时余白用同图模糊衬底，不留灰块。大布
        // 局封顶宽 560 居中，海报不撑满大屏高
        let wideOnly = resolvedCoverURL == nil
            && displayDrama.coverURL.isEmpty
            && !displayDrama.backdropURL.isEmpty
        let posterRatio: CGFloat = wideOnly
            ? 16.0 / 9.0 : 2.0 / 3.0
        // 1.0.2 定框防溢出：Color.clear 按比例
        // 定死头框，内容 overlay 进框——旧版
        // ZStack 直接 aspectRatio，磁力源宽幅
        // 海报图按自身尺寸把 ZStack 撑出屏宽，
        // 标题左侧被切、内容整体左偏溢出
        // （老板真机图）；与 CoverFrame 同口径
        // 1.0.6 定宽定高：旧版 overlay 里 .fill
        // 模糊海报 aspectRatio(fill) 布局尺寸
        // 超出头框、把 ZStack 撑宽于屏，frame
        // 默认居中 oversized 子视图，标题/规格/
        // 简介左侧被切（老板真机图：Harry 左切、
        // 无常录标题贴边）。现 GeometryReader
        // 拿头框实宽实高，海报与文字栈全部按
        // 实宽定框+clipped，任何图比例/长规格
        // 行都不许撑宽头部
        return Color.clear
            .aspectRatio(posterRatio, contentMode: .fit)
            .frame(
                maxWidth: appearance.prefersLargeLayout
                    ? 560 : .infinity)
            .overlay {
        GeometryReader { geo in
        ZStack(alignment: .bottomLeading) {
            if coverText.isEmpty {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(
                        systemName:
                            "play.rectangle.on.rectangle"
                    )
                    .foregroundStyle(.secondary)
                }
            } else {
                // 1.0.7 大海报铺满(老板定): 前景
                // .fill 填满整框, 竖版短剧海报不
                // 再居中留两侧灰黑边; 模糊衬底去
                // 掉(铺满无余白可衬, 全框 blur28
                // 滚动逐帧重算也是卡顿源)
                ZStack {
                    Color.black
                    CoverImageView(
                        url: CoverURL.make(coverText),
                        // 全宽头图 1080 档，旧 720
                        // 在 390pt@3x 必糊
                        maxPixelSize: 1080,
                        contentMode: .fill)
                        .frame(
                            width: geo.size.width,
                            height: geo.size.height)
                        .clipped()
                }
                .coverBlur(
                    source: provider.manifest.id,
                    explore: false
                )
            }
            // 渐变只压底部托标题简介，上半幅全
            // 透明，海报顶部完整露出不压灰
            LinearGradient(
                colors: [
                    .clear,
                    .clear,
                    Color.black.opacity(0.55),
                    Color.black.opacity(0.82),
                ],
                startPoint: .top, endPoint: .bottom
            )
            .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 10) {
                Text(displayDrama.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .frame(
                        maxWidth: .infinity,
                        alignment: .leading)
                DramaMetaChips(
                    item: displayDrama,
                    sourceName: provider.manifest.name,
                    onDark: true
                )
                if !shortVideoDetail, paidCount > 0 {
                    let hasSVIP = chapters.contains {
                        $0.paidBadge == "SVIP"
                    }
                    let hasVIP = chapters.contains {
                        $0.paidBadge == "VIP"
                    }
                    MetaChip(
                        text: hasSVIP
                            ? "含 SVIP 集，加密集网页可能仅试看或无试看"
                            : (hasVIP
                                ? "含 VIP 集 \(paidCount) 集"
                                : "含付费集 \(paidCount) 集"),
                        systemImage: "crown.fill",
                        onDark: true
                    )
                }
                if !displayDrama.desc.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayDrama.desc)
                            .font(.caption)
                            .foregroundStyle(
                                .white.opacity(0.9))
                            .lineLimit(descExpanded ? nil : 3)
                            .truncationMode(.tail)
                            .fixedSize(
                                horizontal: false,
                                vertical: true)
                            .frame(
                                maxWidth: .infinity,
                                alignment: .leading)
                        Button {
                            Haptics.selection()
                            withAnimation(GlassAnim.fade) {
                                descExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 2) {
                                Text(descExpanded
                                    ? "收起剧情" : "展开剧情")
                                Image(systemName: descExpanded
                                    ? "chevron.up"
                                    : "chevron.down")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                // build265 一屏选集：头部不再摆与
                // 底部悬浮条重复的播放大胶囊（底栏
                // 恒在、动作同 playMain），省出的
                // 高度给选集进首屏
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .padding(.top, 56)
            .frame(
                width: geo.size.width,
                alignment: .leading)
        }
        .frame(
            width: geo.size.width,
            height: geo.size.height,
            alignment: .bottomLeading)
        .clipped()
        }
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .clipped()
    }

    /// 操作行（161 参考布局）：收藏/下载
    /// 选集玻璃圆钮+文字，动作与原头部按钮一致
    private func operationRow(drama: DramaItem) -> some View {
        // build265 紧凑操作行：图标+文字单行胶囊
        // （旧版上下两行约 64 高），给选集让首屏；
        // 动作与原头部按钮一致
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    toggleFavorite()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isFavorite
                            ? "star.fill" : "star")
                        Text(isFavorite ? "已收藏" : "收藏")
                            .font(.subheadline.weight(.medium))
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(
                    isFavorite
                        ? .regular.tint(.white.opacity(0.35))
                            .interactive()
                        : .regular.interactive(),
                    in: Capsule()
                )
                Button {
                    downloadMode.toggle()
                    if downloadMode {
                        showMessage(
                            "下载模式：点一集就下载这一集")
                    } else {
                        message = nil
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: downloadMode
                            ? "checkmark"
                            : "arrow.down.circle")
                        Text(downloadMode
                            ? "完成" : "下载选集")
                            .font(.subheadline.weight(.medium))
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(
                    downloadMode
                        ? .regular.tint(.white.opacity(0.35))
                            .interactive()
                        : .regular.interactive(),
                    in: Capsule()
                )
                Spacer(minLength: 0)
            }
        }
    }

    /// 演员名归一化键（build272 防错脸的精确
    /// 匹配口径）：去空白（含全角空格）、摘掉
    /// 「饰 角色」与括号备注，只剩人名本体；
    /// 补图各路（本源/共用源/缓存/外部）都按
    /// 此键精确对号，不做模糊/包含匹配，防同
    /// 名近名错脸。显示名原样不动
    private static func actorNameKey(
        _ name: String
    ) -> String {
        var text = name
        for separator in ["饰", "（", "(", "：", ":"] {
            if let range = text.range(of: separator) {
                text = String(text[..<range.lowerBound])
            }
        }
        // 中文名去全部空白（「张 三」与「张三」
        // 同人）；外文名空白是词间分隔，只收拢
        // 成单个空格，维基查询才查得到
        let hasCJK = text.unicodeScalars.contains {
            $0.value > 0x2E7F
        }
        if hasCJK {
            return text.filter {
                !$0.isWhitespace && $0 != "\u{3000}"
            }
        }
        return text.split(whereSeparator: {
            $0.isWhitespace
        }).joined(separator: " ")
    }

    /// 按归一化键在照片表里精确找（键本身带
    /// 空格/饰演备注时也能对上）
    private static func actorPhoto(
        _ actor: String, in table: [String: String]
    ) -> String? {
        if let direct = table[actor],
           direct.hasPrefix("http") {
            return direct
        }
        let key = actorNameKey(actor)
        guard !key.isEmpty else { return nil }
        for (name, photo) in table
        where photo.hasPrefix("http")
            && actorNameKey(name) == key {
            return photo
        }
        return nil
    }

    /// 演职行（build270 演员补照片，build272
    /// 补齐）：有照片显圆形头像+名字，补不到
    /// 只显名字胶囊，不假造头像
    @ViewBuilder
    private func castRow(drama: DramaItem) -> some View {
        // 去重（归一化键）：源给重复演员时
        // ForEach 同 id 身份错乱、头像串人
        var seen = Set<String>()
        let actors = (drama.actors
            + supplementedActorNames).filter {
            !Self.actorNameKey($0).isEmpty
                && seen.insert(
                    Self.actorNameKey($0)).inserted
        }
        // 1.0.8 本源没给姓名也挂补源任务 (旧版
        // 整行不出现、任务不跑, 已选源同剧的
        // 姓名/头像永远补不进来); 空态零高占位,
        // 补到姓名原位增量出现, 不阻塞详情首屏
        VStack(alignment: .leading, spacing: 8) {
            if actors.isEmpty {
                Color.clear.frame(height: 0)
            } else {
                Text("演职人员")
                    .font(.subheadline.weight(.semibold))
                ScrollView(
                    .horizontal, showsIndicators: false
                ) {
                    HStack(spacing: 14) {
                        ForEach(actors, id: \.self) {
                            actor in
                            VStack(spacing: 6) {
                                let photo = Self.actorPhoto(
                                    actor,
                                    in: drama.actorPhotoURLs)
                                    ?? Self.actorPhoto(
                                        actor,
                                        in: supplementedActorPhotos)
                                    ?? ""
                                if photo.isEmpty {
                                    // build271 不再灰头像
                                    // 冒充：补不到只显名字
                                    Text(actor)
                                        .font(.subheadline
                                            .weight(.semibold))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .padding(
                                            .horizontal, 14)
                                        .frame(
                                            maxWidth: 140,
                                            minHeight: 44)
                                        .glassEffect(
                                            .clear,
                                            in: Capsule())
                                } else {
                                    CoverImageView(
                                        url: CoverURL.make(
                                            photo),
                                        maxPixelSize: 160)
                                        .frame(
                                            width: 52,
                                            height: 52)
                                        .clipShape(Circle())
                                    Text(actor)
                                        .font(.caption)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(
                                            width: 72,
                                            alignment: .center)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // build272 补图任务认演员表本身：旧
        // 版只认 drama.id，列表条目先带演员
        // 上屏跑一轮、detail 晚到演员表变长
        // 时任务不重跑，新演员永远没人补；
        // 现演员表/自带头像变化即重跑（已查
        // 过的人靠 actorPhotoAttempted 跳过，
        // 不重复打源）。1.0.8 任务 id 只认本源
        // 演员表, 不认补来的姓名: 补名增量上屏
        // 不许把正在跑的补图任务取消重开
        .task(
            id: drama.id + "|"
                + drama.actors.joined(separator: ",")
                + "|"
                + drama.actorPhotoURLs.keys
                    .sorted().joined(separator: ",")
        ) {
            await supplementActorPhotos(drama: drama)
        }
    }

    /// 演员照片补源（build271 老板定自动适
    /// 配，build272 修到全补）：本源没给照片
    /// 的演员，先查本机缓存，再向勾选共用源
    /// 同剧补（串行、只查勾选源、18+ 源不
    /// 查），还缺的走外部人物图（维基百科精
    /// 确同名，见 fetchWikipediaActorPhotos）。
    /// 旧版只补到 1 个的原因（逐条已修）：
    /// 1) detail/列表头像全有全无合并，1 张
    ///    顶掉整表（displayDrama 已改逐人并）；
    /// 2) 共用源补图多加了「当前源必须在勾
    ///    选集里」一道门，从未勾选源（聚合/
    ///    爱优腾等）进详情时共用源一路全被
    ///    跳过，只剩维基百科碰运气——现只认
    ///    「被查的源在勾选集里」，当前源是谁
    ///    不影响向勾选源查公开演职照片，不合
    ///    并任何历史/收藏；
    /// 3) 补图任务只认 drama.id，detail 晚到
    ///    的新演员不重跑（castRow 已改）；
    /// 4) 共用源只试第一个同名命中、且只看
    ///    detail 头像表，命中条目本身带的头
    ///    像不用、同名多条（不同年份/季）后
    ///    面带头像的那条试不到——现逐条试至
    ///    多 3 条同名命中，列表+detail 都收；
    /// 5) 名字带空格/「饰 角色」时精确键对
    ///    不上整张丢弃——现归一化键精确对号；
    /// 6) 外部适配只查前 12 人、只查中文维
    ///    基精确标题，消歧义页「张三（演员）」
    ///    与外文名全漏——现全员分批查 + 消歧
    ///    义搜索兜底 + 英文维基兜底。
    /// 防错脸：各路都只认归一化后精确同名，
    /// 外部再加演员类描述/消歧义后缀校验；
    /// 18+ 源整路不外查（本源自带头像照显）
    private func supplementActorPhotos(
        drama: DramaItem
    ) async {
        // 1.0.8 审计补齐: 本源没给姓名时向已选
        // 源同剧补姓名+头像 (旧版只补已有姓名的
        // 头像); 全程后台串行、总限时 30 秒超时
        // 跳过剩余路, 增量合并上屏, 不阻塞详情
        // 首屏/选集/播放。18+ 整路不外查 (含补
        // 姓名), 本源自带姓名/头像照显
        guard provider.manifest.adult != true
        else { return }
        let deadline = Date().addingTimeInterval(30)
        func knownNames() -> [String] {
            var seen = Set<String>()
            return (drama.actors
                + supplementedActorNames).filter {
                let key = Self.actorNameKey($0)
                return !key.isEmpty
                    && seen.insert(key).inserted
            }
        }
        func stillMissing() -> [String] {
            knownNames().filter {
                Self.actorPhoto(
                    $0, in: drama.actorPhotoURLs) == nil
                    && Self.actorPhoto(
                        $0,
                        in: supplementedActorPhotos) == nil
                    && !actorPhotoAttempted.contains(
                        Self.actorNameKey($0))
            }
        }
        let titleKey = SharedLibrary
            .normalizeTitle(drama.title)
        let nameAttemptKey = drama.id + "|" + titleKey
        let shouldSeekNames = drama.actors.isEmpty
            && supplementedActorNames.isEmpty
            && !titleKey.isEmpty
            && !castNameSupplementAttempted
                .contains(nameAttemptKey)
        guard shouldSeekNames
            || !stillMissing().isEmpty
        else { return }
        var attemptedNames = stillMissing()
        defer {
            // 完整跑完一轮才记已查：任务中途被
            // 演员表变化取消时不记，新一轮重查
            if !Task.isCancelled {
                for name in attemptedNames {
                    actorPhotoAttempted.insert(
                        Self.actorNameKey(name))
                }
                if shouldSeekNames {
                    castNameSupplementAttempted
                        .insert(nameAttemptKey)
                }
            }
        }
        // 本机缓存先行（归一化键对号）
        var cache = UserDefaults.standard
            .dictionary(forKey: "actorPhotoCache.v1")
            as? [String: String] ?? [:]
        var newlyFound: [String: String] = [:]
        for name in stillMissing() {
            if let photo = Self.actorPhoto(
                name, in: cache) {
                newlyFound[name] = photo
            }
        }
        if !newlyFound.isEmpty {
            supplementedActorPhotos.merge(newlyFound) {
                _, new in new
            }
        }
        // 共用源同剧补：只查勾选源（未勾选不
        // 查、18+ 不查、当前源不重复查自己），
        // 串行逐源逐条, 过总限时即停
        let currentId = provider.manifest.id
        if !titleKey.isEmpty,
           shouldSeekNames || !stillMissing().isEmpty {
            for otherId in settings.sharedHistorySources
            where otherId != currentId {
                if Task.isCancelled
                    || Date() >= deadline { break }
                if !shouldSeekNames,
                   stillMissing().isEmpty { break }
                if shouldSeekNames,
                   !supplementedActorNames.isEmpty,
                   stillMissing().isEmpty { break }
                guard let other = moduleStore
                    .provider(for: otherId),
                      other.manifest.adult != true,
                      let page = try? await other.search(
                        page: 1, query: drama.title,
                        timeout: 6)
                else { continue }
                // 同名命中逐条试（至多 3 条，防同
                // 名不同剧把头像查错人：标题归一
                // 化必须完全相等才算同剧）
                let hits = page.items.filter {
                    SharedLibrary.normalizeTitle(
                        $0.title) == titleKey
                }.prefix(3)
                var foundCountHere = 0
                var namesCountHere = 0
                for hit in hits {
                    var foundHere: [String: String] = [:]
                    if Task.isCancelled
                        || Date() >= deadline { break }
                    // 本源没姓名: 命中条目自带姓名
                    // 先收 (封顶 20 人防整表灌入),
                    // 增量上屏, 后续路只补其头像
                    if shouldSeekNames,
                       supplementedActorNames.isEmpty {
                        let names = Self
                            .dedupActorNames(hit.actors)
                        if !names.isEmpty {
                            supplementedActorNames = names
                            attemptedNames += names
                            namesCountHere += names.count
                        }
                    }
                    // 命中条目本身带的头像先收
                    for name in stillMissing() {
                        if let photo = Self.actorPhoto(
                            name,
                            in: hit.actorPhotoURLs) {
                            foundHere[name] = photo
                        }
                    }
                    // detail 拉不到不丢已从命中条
                    // 目收到的姓名/头像，照常合并
                    if Date() < deadline,
                       !stillMissing().isEmpty
                        || (shouldSeekNames
                            && supplementedActorNames
                                .isEmpty),
                       let detail = try? await other
                        .detail(sourceId: hit.sourceId) {
                        if shouldSeekNames,
                           supplementedActorNames.isEmpty {
                            let names = Self
                                .dedupActorNames(
                                    detail.drama.actors)
                            if !names.isEmpty {
                                supplementedActorNames
                                    = names
                                attemptedNames += names
                                namesCountHere
                                    += names.count
                            }
                        }
                        for name in stillMissing()
                        where foundHere[name] == nil {
                            if let photo = Self.actorPhoto(
                                name,
                                in: detail.drama
                                    .actorPhotoURLs) {
                                foundHere[name] = photo
                            }
                        }
                    }
                    // 逐条命中即合并，stillMissing
                    // 随即缩小，不为已补到的人再打
                    // 下一条同名命中的 detail
                    if !foundHere.isEmpty {
                        supplementedActorPhotos
                            .merge(foundHere) {
                                _, new in new
                            }
                        newlyFound.merge(foundHere) {
                            _, new in new
                        }
                        foundCountHere += foundHere.count
                    }
                }
                if foundCountHere > 0
                    || namesCountHere > 0 {
                    DiaryStore.shared.add(
                        "演员照片：\(other.manifest.name) "
                            + "补到姓名 \(namesCountHere) 人、"
                            + "头像 \(foundCountHere) 张")
                }
            }
        }
        // 外部自动适配：维基百科人物图（全员，
        // 只补头像不补姓名; 过总限时不新开查）
        if !stillMissing().isEmpty,
           !Task.isCancelled, Date() < deadline {
            let external = await Self
                .fetchWikipediaActorPhotos(
                    names: stillMissing(),
                    deadline: deadline)
            if !external.isEmpty {
                supplementedActorPhotos.merge(external) {
                    _, new in new
                }
                newlyFound.merge(external) {
                    _, new in new
                }
                DiaryStore.shared.add(
                    "演员照片：外部适配补到 "
                        + "\(external.count) 张")
            }
        }
        // 本轮新补到的全进本机缓存（旧版只缓存
        // 外部适配的，共用源补的每次进详情重查）;
        // 缓存封顶 500 条, 超了先丢旧条目不丢本轮
        if !newlyFound.isEmpty {
            for (name, photo) in newlyFound {
                cache[name] = photo
            }
            if cache.count > 500 {
                for key in Array(cache.keys)
                where newlyFound[key] == nil {
                    if cache.count <= 500 { break }
                    cache.removeValue(forKey: key)
                }
            }
            UserDefaults.standard.set(
                cache, forKey: "actorPhotoCache.v1")
        }
        // 日记脱敏 (1.0.8): 只留源/人数定位,
        // 不记剧名与演员姓名
        let remaining = knownNames().filter {
            Self.actorPhoto(
                $0, in: drama.actorPhotoURLs) == nil
                && Self.actorPhoto(
                    $0,
                    in: supplementedActorPhotos) == nil
        }
        DiaryStore.shared.add(
            "演员照片：源=\(provider.manifest.id) 共 "
                + "\(knownNames().count) 人，"
                + "仍缺头像 \(remaining.count) 人")
    }

    /// 补姓名去重封顶: 归一化键去重、空名丢弃,
    /// 至多 20 人 (防源整表灌入撑爆演职行)
    private static func dedupActorNames(
        _ names: [String]
    ) -> [String] {
        var seen = Set<String>()
        return Array(names.filter {
            let key = actorNameKey($0)
            return !key.isEmpty
                && seen.insert(key).inserted
        }.prefix(20))
    }

    /// 维基百科人物图（build272 全补）：中
    /// 文维基精确同名批量查（分批 20，不再
    /// 只查前 12 人）→ 还缺的逐人搜消歧义
    /// 条目「姓名（演员）」→ 还缺的英文维基
    /// 精确同名（外文演员）。防错脸：标题必
    /// 须与演员名精确相等（消歧义页须是
    /// 「姓名（演员/艺人/歌手/导演/主持人）」
    /// 形态），且描述（有的话）须带演员类
    /// 词；搜索兜底描述为空不认（搜索结果
    /// 本身是模糊的，靠描述/后缀双保险）。
    /// 失败静默回已找到的部分
    private static func fetchWikipediaActorPhotos(
        names: [String], deadline: Date
    ) async -> [String: String] {
        // 查询名用归一化本体（摘饰演备注/空白）
        var queryNames: [String: String] = [:]
        for name in names {
            let key = actorNameKey(name)
            if !key.isEmpty { queryNames[key] = name }
        }
        guard !queryNames.isEmpty else { return [:] }
        var found: [String: String] = [:]
        // 中文维基精确标题分批查
        let keys = Array(queryNames.keys)
        var index = 0
        while index < keys.count {
            if Task.isCancelled
                || Date() >= deadline { break }
            let batch = Array(
                keys[index..<min(index + 20, keys.count)])
            index += 20
            let batchFound = await fetchWikipediaExact(
                host: "zh.wikipedia.org", names: batch)
            for (key, photo) in batchFound {
                if let display = queryNames[key] {
                    found[display] = photo
                }
            }
        }
        // 消歧义搜索兜底（逐人，仍缺才查）
        for (key, display) in queryNames
        where found[display] == nil
            && key.unicodeScalars.contains(
                where: { $0.value > 0x2E7F }) {
            if Task.isCancelled
                || Date() >= deadline { break }
            if let photo = await fetchWikipediaSearch(
                name: key) {
                found[display] = photo
            }
        }
        // 英文维基精确标题兜底（外文演员名）
        let stillKeys = queryNames.filter {
            found[$0.value] == nil
        }.map(\.key)
        if !stillKeys.isEmpty, !Task.isCancelled,
           Date() < deadline {
            let enFound = await fetchWikipediaExact(
                host: "en.wikipedia.org",
                names: stillKeys)
            for (key, photo) in enFound {
                if let display = queryNames[key] {
                    found[display] = photo
                }
            }
        }
        return found
    }

    /// 演员类描述词（防同名错人）
    private static let actorDescriptionMarks = [
        "演员", "艺人", "歌手", "导演", "主持人",
        "actor", "actress", "singer", "director",
    ]

    /// 维基百科精确标题批量查：标题与演员名
    /// 精确相等（重定向/规范化映射回原名后
    /// 再比）、有缩略图、描述为空或带演员类
    /// 词才认
    private static func fetchWikipediaExact(
        host: String, names: [String]
    ) async -> [String: String] {
        guard !names.isEmpty else { return [:] }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/w/api.php"
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(
                name: "prop",
                value: "pageimages|description"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "pithumbsize", value: "200"),
            URLQueryItem(name: "redirects", value: "1"),
            URLQueryItem(
                name: "titles",
                value: names.joined(separator: "|")),
        ]
        guard let url = components.url else { return [:] }
        var request = URLRequest(
            url: url, timeoutInterval: 6)
        request.setValue(
            "LvguoNative/1.0 (iOS; actor photo lookup)",
            forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession
            .shared.data(for: request),
              (response as? HTTPURLResponse)?
                .statusCode == 200,
              let root = (try? JSONSerialization
                .jsonObject(with: data))
                as? [String: Any],
              let query = root["query"] as? [String: Any],
              let pages = query["pages"]
                as? [String: Any]
        else { return [:] }
        // 重定向/规范化映射回原名
        var alias: [String: String] = [:]
        for key in ["normalized", "redirects"] {
            for entry in query[key]
                as? [[String: Any]] ?? [] {
                if let from = entry["from"] as? String,
                   let to = entry["to"] as? String {
                    alias[to] = from
                }
            }
        }
        var found: [String: String] = [:]
        for (_, raw) in pages {
            guard let page = raw as? [String: Any],
                  let title = page["title"] as? String,
                  let thumb = page["thumbnail"]
                    as? [String: Any],
                  let source = thumb["source"] as? String,
                  source.hasPrefix("http")
            else { continue }
            let name = alias[title] ?? title
            guard names.contains(name) else { continue }
            let desc = (page["description"] as? String
                ?? "").lowercased()
            guard desc.isEmpty
                || actorDescriptionMarks.contains(
                    where: desc.contains)
            else { continue }
            found[name] = source
        }
        return found
    }

    /// 中文维基消歧义搜索兜底：搜「姓名 演
    /// 员」，只认标题为「姓名」或「姓名（演
    /// 员/艺人/歌手/导演/主持人）」且描述带
    /// 演员类词、带缩略图的条目，防错脸
    private static func fetchWikipediaSearch(
        name: String
    ) async -> String? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "zh.wikipedia.org"
        components.path = "/w/api.php"
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "generator", value: "search"),
            URLQueryItem(
                name: "gsrsearch", value: name + " 演员"),
            URLQueryItem(name: "gsrlimit", value: "5"),
            URLQueryItem(
                name: "prop",
                value: "pageimages|description"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "pithumbsize", value: "200"),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(
            url: url, timeoutInterval: 6)
        request.setValue(
            "LvguoNative/1.0 (iOS; actor photo lookup)",
            forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession
            .shared.data(for: request),
              (response as? HTTPURLResponse)?
                .statusCode == 200,
              let root = (try? JSONSerialization
                .jsonObject(with: data))
                as? [String: Any],
              let query = root["query"] as? [String: Any],
              let pages = query["pages"]
                as? [String: Any]
        else { return nil }
        let suffixes = ["演员", "艺人", "歌手",
                        "导演", "主持人"]
        for (_, raw) in pages {
            guard let page = raw as? [String: Any],
                  let title = page["title"] as? String,
                  let thumb = page["thumbnail"]
                    as? [String: Any],
                  let source = thumb["source"] as? String,
                  source.hasPrefix("http")
            else { continue }
            let exactTitle = title == name
                || suffixes.contains {
                    title == name + "（" + $0 + "）"
                        || title == name + "(" + $0 + ")"
                }
            guard exactTitle else { continue }
            let desc = (page["description"] as? String
                ?? "").lowercased()
            guard actorDescriptionMarks.contains(
                where: desc.contains)
            else { continue }
            return source
        }
        return nil
    }

    /// 资料卡（161 参考布局）：双列标签胶囊，
    /// 年份/类型/时长/评分/集数/来源 + 标签行；
    /// 源没给的项不出现
    @ViewBuilder
    private func infoCard(drama: DramaItem) -> some View {
        let rows: [(String, String)] = [
            ("年份", drama.year),
            ("类型", drama.typeName),
            ("时长", drama.durationText),
            ("集数", drama.totalEpisodes > 0
                ? "共 \(drama.totalEpisodes) 集" : ""),
            ("来源", provider.manifest.name),
        ].filter { !$0.1.isEmpty }
        if !rows.isEmpty || !drama.tags.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("资料")
                    .font(.subheadline.weight(.semibold))
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10),
                    ],
                    spacing: 10
                ) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 6) {
                            Text(row.0)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(row.1)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        // build271 资料同选集同圆角同
                        // 高; 1.0.7 同选集改实体底,
                        // 不逐格玻璃采样
                        .background(
                            Color.primary.opacity(0.07),
                            in: RoundedRectangle(
                                cornerRadius: 12))
                    }
                }
                if !drama.tags.isEmpty {
                    ScrollView(
                        .horizontal, showsIndicators: false
                    ) {
                        GlassEffectContainer(spacing: 6) {
                            HStack(spacing: 6) {
                                ForEach(drama.tags, id: \.self) {
                                    tag in
                                    MetaChip(
                                        text: tag,
                                        systemImage: "tag")
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            // build271 资料块背景和选集一样：选集
            // 区没有白卡底、直接落在页面底上，
            // 资料也不再套白底卡
        }
    }

    /// 章节季标签（对齐安卓 chapterSeasonOf）：读模块
    /// 原始 season 字段，别名 seasonNumber/season_index 等
    /// 依次兜底（season 为空串也继续找别名）；字符串
    /// 原样去空白、数字整数化；无字段为空串（不分组）
    private func chapterSeasonLabel(_ chapter: ChapterItem) -> String {
        for key in ["season", "seasonNumber", "season_index",
                    "season_number", "seasonIndex"] {
            switch chapter.raw[key] {
            case let text as String:
                let label = text.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                if !label.isEmpty { return label }
            case let number as NSNumber
                where !Self.isBooleanValue(number):
                let value = number.doubleValue
                return value == value.rounded()
                    ? String(Int(value)) : String(value)
            default:
                continue
            }
        }
        return ""
    }

    /// 季标签归一键（去重/对号用，展示仍用原标签）：
    /// 「第1季」「第一季」「S1」「Season 1」「1」同属
    /// 第 1 季归一成同一键，不再各占一个选季胶囊；
    /// 解析不出季号的标签去空白小写后原样比较
    private func normalizedSeasonKey(_ label: String) -> String {
        let text = label.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        if let number = Int(text), number >= 1 {
            return "season:\(number)"
        }
        if let number = SeriesSeason.seasonNumber(from: text) {
            return "season:\(number)"
        }
        if let number = SeriesSeason.chineseNumber(text),
           number >= 1 {
            return "season:\(number)"
        }
        // 「1季」「1.0」这类裸写法同样归一
        var bare = text.filter { !$0.isWhitespace }
        if bare.hasSuffix("季") || bare.hasSuffix("部") {
            bare = String(bare.dropLast())
        }
        if let number = Int(bare), number >= 1 {
            return "season:\(number)"
        }
        if let value = Double(bare), value >= 1,
           value == value.rounded() {
            return "season:\(Int(value))"
        }
        if let number = SeriesSeason.chineseNumber(bare),
           number >= 1 {
            return "season:\(number)"
        }
        return bare.lowercased()
    }

    /// 章节季分组（出现顺序、按归一键去重，同安卓
    /// distinct 口径再加标签归一；保留先出现的写法展示）
    private var chapterSeasons: [String] {
        var seen: [String] = []
        var seenKeys: Set<String> = []
        for chapter in chapters {
            let label = chapterSeasonLabel(chapter)
            guard !label.isEmpty else { continue }
            if seenKeys.insert(normalizedSeasonKey(label)).inserted {
                seen.append(label)
            }
        }
        return seen
    }

    /// 整合一行时补在跨条目季后面的章节季：同一季只
    /// 留跨条目那个（安卓 330 去重口径，比较走归一键：
    /// 跨条目「第1季」与章节「1」也算同一季不重复补）
    private var extraChapterSeasons: [String] {
        guard chapterSeasons.count > 1 else { return [] }
        var crossKeys = Set(seasons.map { "season:\($0.season)" })
        for entry in seasons {
            crossKeys.insert(normalizedSeasonKey(entry.label))
        }
        return chapterSeasons.filter {
            !crossKeys.contains(normalizedSeasonKey($0))
        }
    }

    /// 当前生效的章节季：选中值按归一键在本条目分组
    /// 里对号（选中「1」、分组展示「第1季」也认），
    /// 对不上（切季换条目/刷新换集）回落第一季
    private var effectiveChapterSeason: String {
        let key = normalizedSeasonKey(chapterSeason)
        if !chapterSeason.isEmpty,
           let match = chapterSeasons.first(where: {
               normalizedSeasonKey($0) == key
           }) {
            return match
        }
        return chapterSeasons.first ?? ""
    }

    /// 选集可见下标（保留原下标供播放/下载/历史对号）：
    /// 多季分组时只显当前章节季，无分组全显
    private var visibleChapterIndices: [Int] {
        guard chapterSeasons.count > 1 else {
            return Array(chapters.indices)
        }
        let seasonKey = normalizedSeasonKey(effectiveChapterSeason)
        return chapters.indices.filter {
            normalizedSeasonKey(chapterSeasonLabel(chapters[$0]))
                == seasonKey
        }
    }

    /// 选集派生快照（同步安卓 390 选集不卡）：body
    /// 每次重算只扫一遍 chapters 派生全部选集数据，
    /// 再往下传。旧版 chapterSeasons/extra/effective/
    /// visible/groupLabel 各是计算属性，body 条件、
    /// 选季行每颗胶囊、分组行每颗胶囊各触发一轮全
    /// 量扫描（每集读 raw 字典五键 + 标签归一），百
    /// 集剧一次 body 重算几十轮扫描，点分组/选季先
    /// 卡在派生上才轮到网格更新。口径与各计算属性
    /// 逐项一致（归一去重、跨条目去重、有效季回落、
    /// 可见下标保留原下标、30 集一组标签）
    private struct EpisodeDerived {
        var chapterSeasons: [String] = []
        var extraChapterSeasons: [String] = []
        var effectiveChapterSeason: String = ""
        var visibleIndices: [Int] = []
        var groupLabels: [String] = []
    }

    private func makeEpisodeDerived() -> EpisodeDerived {
        var derived = EpisodeDerived()
        // 单遍：每集季标签与归一键只算一次，后面
        // 分组/有效季/可见筛选全部复用
        var keys: [String] = []
        keys.reserveCapacity(chapters.count)
        var seenKeys: Set<String> = []
        for chapter in chapters {
            let label = chapterSeasonLabel(chapter)
            let key = label.isEmpty
                ? "" : normalizedSeasonKey(label)
            keys.append(key)
            if !label.isEmpty,
               seenKeys.insert(key).inserted {
                derived.chapterSeasons.append(label)
            }
        }
        if derived.chapterSeasons.count > 1 {
            var crossKeys = Set(
                seasons.map { "season:\($0.season)" })
            for entry in seasons {
                crossKeys.insert(
                    normalizedSeasonKey(entry.label))
            }
            derived.extraChapterSeasons =
                derived.chapterSeasons.filter {
                    !crossKeys.contains(
                        normalizedSeasonKey($0))
                }
            let selectedKey =
                normalizedSeasonKey(chapterSeason)
            if !chapterSeason.isEmpty,
               let match = derived.chapterSeasons
                   .first(where: {
                       normalizedSeasonKey($0)
                           == selectedKey
                   }) {
                derived.effectiveChapterSeason = match
            } else {
                derived.effectiveChapterSeason =
                    derived.chapterSeasons.first ?? ""
            }
            let seasonKey = normalizedSeasonKey(
                derived.effectiveChapterSeason)
            derived.visibleIndices =
                chapters.indices.filter {
                    keys[$0] == seasonKey
                }
        } else {
            derived.effectiveChapterSeason =
                derived.chapterSeasons.first ?? ""
            derived.visibleIndices = Array(chapters.indices)
        }
        // 分组标签从可见下标直接切（旧版 groupLabel
        // 每颗胶囊重算一遍 visibleChapterIndices）
        let visible = derived.visibleIndices
        var start = 0
        while start < visible.count {
            let end = min(
                visible.count, start + Self.groupSize) - 1
            let first = chapters[visible[start]].episodeLabel
            let last = chapters[visible[end]].episodeLabel
            derived.groupLabels.append(
                first == last ? first : "\(first)-\(last)")
            start += Self.groupSize
        }
        return derived
    }

    /// 详情到集后对齐选季与分组：续播集所在章节季先
    /// 选中、分组停在续播集那组（无续播停第一组）
    private func alignSeasonSelectionToResume() {
        // 只在首次到集/用户未手动选过时对齐：
        // 缓存先行后网络刷新再到集，不许把用户
        // 刚选的组/季顶回续播组
        guard !manualSeasonSelection else { return }
        guard let index = resumeIndex,
              chapters.indices.contains(index) else {
            selectedGroup = 0
            return
        }
        if chapterSeasons.count > 1 {
            let label = chapterSeasonLabel(chapters[index])
            if !label.isEmpty { chapterSeason = label }
        }
        if let position = visibleChapterIndices.firstIndex(of: index) {
            selectedGroup = position / Self.groupSize
        } else {
            selectedGroup = 0
        }
    }

    /// 选季行（修复轮 30）：同系列各季合成一页，点任
    /// 意一季在本页内换季（重拉该季详情与选集），不
    /// 用退回列表再找。当前季按条目 id 对号高亮
    private func seasonPicker(
        _ derived: EpisodeDerived
    ) -> some View {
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
                                // 命中高补到 44（旧版胶囊
                                // 约 30 高，贴边难中）
                                .frame(minHeight: 44)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            entry.entry.id == activeItem.id
                                ? .regular.tint(.white.opacity(0.35))
                                : .regular,
                            in: Capsule()
                        )
                    }
                    // 章节季补在同一行（安卓 330 整合）：
                    // 点选只筛本条目集数，不换条目
                    ForEach(derived.extraChapterSeasons, id: \.self) { label in
                        Button {
                            Haptics.selection()
                            manualSeasonSelection = true
                            chapterSeason = label
                            selectedGroup = 0
                        } label: {
                            Text(label)
                                .font(.footnote.weight(
                                    label == derived.effectiveChapterSeason
                                        ? .semibold : .regular
                                ))
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            label == derived.effectiveChapterSeason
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
        // 点当前季给震动反馈，不再静默无反应
        guard target.entry.id != activeItem.id else {
            Haptics.selection()
            return
        }
        withAnimation(GlassAnim.select) {
            currentItem = target.entry
            drama = nil
            chapters = []
            chapterSeason = ""
            selectedGroup = 0
            manualSeasonSelection = false
            errorText = nil
            message = nil
            resolvingIndex = nil
            resolvingSince = nil
            // 在途任务代次作废：旧季取址收尾
            // 不许清新季标记或写新季状态
            resolvingToken += 1
            // 下载模式是上一季的：不清会让新季
            // 点集直接下载
            downloadMode = false
        }
        Task { await loadDetail() }
    }

    /// seasons() 结果建菜单（选季约定，2.3.5）：每项用扁
    /// 平字段直建条目（完整 drama 为底，扁平 id/sourceId/
    /// title/cover/totalEpisode 覆盖），季号/标签从
    /// remark/title 解析；同季多条时首条赢、与当前条目
    /// 同 id 的那条可替换。模块给什么用什么，不补当前
    /// 季。返回按季号排好的全部可用季（调用方数够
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
        return found.values.sorted { $0.season < $1.season }
    }

    /// 真布尔判定：NSNumber(1) is Bool 在 Swift 里为真
    /// （桥接转换），用 is Bool 排除会把季号 1 误杀；
    /// 按 CFBoolean 类型 id 判，数字 1 不受影响
    private static func isBooleanValue(_ value: Any) -> Bool {
        CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
    }

    /// seasons() 项的显式季号：扁平字段优先、drama
    /// 内嵌兜底，认 number/season/seasonNumber/
    /// season_number/seasonIndex（与章节季别名同口径）；
    /// Bool 不是季号（NSNumber 会把 true 读成 1），
    /// 非正数不认。都没有返回 nil 走标题解析
    private static func explicitSeasonNumber(
        _ item: [String: Any]
    ) -> Int? {
        let drama = item["drama"] as? [String: Any]
        for key in ["number", "season", "seasonNumber",
                    "season_number", "seasonIndex"] {
            for source in [item, drama] {
                guard let value = source?[key],
                      !isBooleanValue(value), !(value is NSNull)
                else { continue }
                if let text = value as? String,
                   let number = SeriesSeason.seasonNumber(from: text) {
                    return number
                }
                let number = JSON.dictInt(value)
                if number >= 1 { return number }
            }
        }
        return nil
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
        if let number = Self.explicitSeasonNumber(item) {
            // 模块给的权威季号优先（红果 seasons() 每项
            // 带 number=index+1，标题常是专辑名不带季
            // 标记、remark 是集数）：旧版忽略 number 只
            // 解析标题，10 项只认出无标记的第一季建 1 季
            season = number
            label = "第 \(number) 季"
        } else if let parsed = SeriesSeason.parse(title) {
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

    /// 同系列各季查找：只调模块 seasons()，给什么
    /// 用什么（内容决定归源，宿主不合成）；模块未
    /// 声明能力/调用失败/不足两季都不显示选季行，
    /// 不再回退标题搜索建季。结果记日记定位
    @MainActor
    private func lookupSeasons() async {
        guard provider.manifest.capabilities.contains("seasons") else {
            DiaryStore.shared.add("选季：模块未声明 seasons 能力，不显示选季行")
            return
        }
        guard let items = await provider.fetchSeasons(
            sourceId: activeItem.sourceId
        ) else {
            // 失败复位：下次 loadDetail（重试/切季）
            // 还能再查，不因一次失败整页没选季行
            seasonLookupDone = false
            DiaryStore.shared.add("选季：模块 seasons() 调用失败，不显示选季行")
            return
        }
        let built = buildSeasons(from: items)
        DiaryStore.shared.add(
            "选季：模块 seasons() 取回 \(items.count) 项，建菜单 \(built.count) 季"
        )
        if built.count >= 2 {
            seasons = built
        }
    }

    /// 续播目标集下标：按历史里的集号在最新选集里匹配
    /// （HistoryResume，与 Flutter resumeEpisodeIndex 一致）；
    /// 没有历史时从第一集开始。
    private var resumeIndex: Int? {
        guard !chapters.isEmpty else { return nil }
        guard let entry = historyEntry else { return 0 }
        let episodeNumber = entry.episodeNumber
        // build265 不串集：历史下标处的集号与历史
        // 集号对得上才信它的季号——选集重排/更新
        // 后下标可能指向别集，拿它的季号过滤会
        // 把续播钉到错季；对不上季号传 0，靠集号
        // +最近下标匹配
        let preferredSeason =
            chapters.indices.contains(entry.episodeIndex)
            && HistoryResume.episodeNumber(
                fromLabel: chapters[entry.episodeIndex]
                    .episodeLabel) == episodeNumber
            ? chapters[entry.episodeIndex].season : 0
        return HistoryResume.chapterIndex(
            chapters: chapters, episodeNumber: episodeNumber,
            finished: entry.finished,
            preferredIndex: entry.episodeIndex,
            season: preferredSeason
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

    /// 主播放动作：头部大胶囊与底部悬浮条共用，
    /// 逻辑与原底部主按钮一字不改
    private func playMain() {
        guard resumeIndex != nil, !chapters.isEmpty else {
            showMessage("选集还没加载好，请稍候")
            return
        }
        Task { @MainActor in
            await OwnAccountStore.shared.pullIncremental(
                historyStore: historyStore, force: true)
            guard let index = resumeIndex,
                  chapters.indices.contains(index) else {
                showMessage("选集还没加载好，请稍候")
                return
            }
            play(chapter: chapters[index], index: index)
        }
    }

    /// 底部悬浮玻璃信息条（161 参考布局）：
    /// 下载圆钮 + 标题/集数信息 + 播放胶囊，
    /// 整条官方玻璃；动作与原双胶囊一致
    private var bottomCapsuleContent: some View {
        let resume = resumeIndex
        let playTitle = mainPlayTitle(resumeIndex: resume)
        let drama = displayDrama
        return HStack(spacing: 10) {
            if !shortVideoDetail {
                Button {
                    downloadMode.toggle()
                    if downloadMode {
                        showMessage("下载模式：点一集就下载这一集")
                    } else {
                        message = nil
                    }
                } label: {
                    GlassCircleLabel(
                        systemImage: downloadMode
                            ? "checkmark" : "arrow.down.circle",
                        tinted: downloadMode,
                        clearGlass: true
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    downloadMode ? "完成下载选集" : "下载选集")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(drama.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(playTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                playMain()
            } label: {
                HStack(spacing: 6) {
                    if resolvingIndex != nil {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "play.fill")
                    }
                    Text(playTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            // build271 继续播放真液态玻璃：clear
            // 透明玻璃带主题色，不再白底实心
            .glassEffect(
                .clear.tint(
                    appearance.themeColor.seed.opacity(0.55)
                ).interactive(),
                in: Capsule()
            )
            .accessibilityLabel(playTitle)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(
            .clear, in: RoundedRectangle(cornerRadius: 24)
        )
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private func mainPlayTitle(resumeIndex: Int?) -> String {
        // 短视频去集数：只说播放/继续播放
        if shortVideoDetail {
            return historyEntry == nil ? "播放" : "继续播放"
        }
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

    /// 选集列表只吃 body 算好的派生快照，不再在
    /// 渲染里触发任何全量扫描（见 EpisodeDerived）
    private func episodeList(
        _ derived: EpisodeDerived
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // 选集行（161 参考布局）：标题 + 集数
            // 胶囊 + 全部选集 + 正序/倒序胶囊；
            // 季数胶囊在上方选季行（原功能）
            HStack(spacing: 8) {
                Text(downloadMode ? "点选要下载的集数" : "选集")
                    .font(.subheadline.weight(.semibold))
                MetaChip(
                    text: "共 \(chapters.count) 集",
                    systemImage: "list.number")
                Spacer(minLength: 0)
                // build265 定位上次：有真历史才出，
                // 点按回分页并对齐续播季/组（全部
                // 选集里续播集可能远在屏外）
                if historyEntry != nil {
                    Button {
                        Haptics.selection()
                        manualSeasonSelection = false
                        showAllEpisodes = false
                        episodeReversed = false
                        alignSeasonSelectionToResume()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "location.fill")
                            Text("上次")
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular, in: Capsule())
                    .accessibilityLabel("定位到上次看到的集数")
                }
                Button {
                    Haptics.selection()
                    withAnimation(GlassAnim.select) {
                        showAllEpisodes.toggle()
                    }
                } label: {
                    Text(showAllEpisodes ? "分页选集" : "全部选集")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(
                    showAllEpisodes
                        ? .regular.tint(.white.opacity(0.35))
                        : .regular,
                    in: Capsule()
                )
                Button {
                    Haptics.selection()
                    withAnimation(GlassAnim.select) {
                        episodeReversed.toggle()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: episodeReversed
                            ? "arrow.down" : "arrow.up")
                        Text(episodeReversed ? "倒序" : "正序")
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(
                    episodeReversed
                        ? .regular.tint(.white.opacity(0.35))
                        : .regular,
                    in: Capsule()
                )
            }
            // 分组下标夹紧：切季/刷新后组数变少，
            // 旧 selectedGroup 越界时高亮与切片
            // 同认夹紧值，不出现无高亮空组
            let effectiveGroup = min(
                max(selectedGroup, 0),
                max(0, derived.groupLabels.count - 1))
            if !showAllEpisodes, derived.groupLabels.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(
                            Array(derived.groupLabels.enumerated()),
                            id: \.offset
                        ) { group, label in
                            Button {
                                Haptics.selection()
                                manualSeasonSelection = true
                                selectedGroup = group
                            } label: {
                                Text(label)
                                    .font(.footnote.weight(
                                        effectiveGroup == group ? .semibold : .regular
                                    ))
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(
                                effectiveGroup == group
                                    ? .regular.tint(.white.opacity(0.35))
                                    : .regular,
                                in: Capsule()
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // build265 不串集：先按正序切当前组、
            // 再组内倒序——旧版全表倒序后切组，
            // 倒序时续播组切片变成另一头集数，
            // 定位与分组标签对不上。全部选集
            // 倒序仍全表倒序
            let forward = derived.visibleIndices
            let start = showAllEpisodes ? 0
                : effectiveGroup * Self.groupSize
            let end = showAllEpisodes
                ? forward.count
                : min(forward.count, start + Self.groupSize)
            let visible = episodeReversed
                ? Array(forward[start..<end].reversed())
                : Array(forward[start..<end])
            // 1.0.7 续播下标/历史只算一遍往下传:
            // 旧版每格闭包里各算 resumeIndex(扫
            // 集表匹配)+historyEntry(扫历史表),
            // 全部选集数百格 body 每重算付数百遍
            let resume = resumeIndex
            let history = historyEntry
            let hasHistory = history != nil
            LazyVGrid(
                columns: [GridItem(
                    .adaptive(
                        minimum: appearance
                            .prefersLargeLayout ? 92 : 76),
                    spacing: 10)],
                spacing: 10
            ) {
                // id 认集下标不认位置：切组/倒序/
                // 切季时格子身份跟集走，不串集复用
                ForEach(visible, id: \.self) { index in
                    let chapter = chapters[index]
                    Button {
                        Haptics.selection()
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
                            } else if index == resume,
                                      hasHistory,
                                      history?.finished
                                        != true {
                                // 续播定位标：上次看到
                                // 这集一眼认出
                                Image(systemName: "play.fill")
                                    .font(.caption2)
                            }
                            if downloadMode {
                                Image(systemName: "arrow.down")
                                    .font(.caption2)
                            }
                            Text(chapter.episodeLabel)
                                .font(.footnote.weight(
                                    index == resume
                                        && hasHistory
                                        ? .bold : .regular))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(
                            RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    // 1.0.7 选集格改实体底: 每格一
                    // 块液态玻璃滚动时逐格重采样背
                    // 景, 30~数百格是详情滚动卡顿
                    // 主因; 实体半透底视觉同档, 玻
                    // 璃只留浮层控件(同 MetaChip
                    // 口径)
                    .background(
                        index == resume
                            && hasHistory
                            ? appearance.themeColor.seed
                                .opacity(0.35)
                            : Color.primary.opacity(0.07),
                        in: RoundedRectangle(
                            cornerRadius: 12))
                    .accessibilityLabel(
                        index == resume
                            && hasHistory
                            ? "第 \(chapter.episodeLabel) 集，上次看到这里"
                            : "第 \(chapter.episodeLabel) 集")
                    .referenceScrollTransition()
                    // VIP/付费徽标挂右上角小标，不遮集号
                    // （只标识不绕过，点集行为不变）
                    .overlay(alignment: .topTrailing) {
                        if !chapter.paidBadge.isEmpty {
                            Text(chapter.paidBadge)
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(
                                    Color.orange
                                        .opacity(0.45),
                                    in: Capsule())
                                .padding(4)
                                .allowsHitTesting(false)
                        }
                    }
                    // 不 disabled：取址在途点集进
                    // play() 拿提示，不做死按钮
                }
            }
            if chapters.isEmpty && !loading {
                VStack(alignment: .leading, spacing: 8) {
                    Text("模块没有返回集数")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    // 空集数给重试：旧版死胡同，
                    // 只能退出重进
                    Button {
                        Haptics.tap()
                        Task { await loadDetail(force: true) }
                    } label: {
                        Text("重试")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular, in: Capsule())
                }
            }
        }
    }

    // MARK: - 数据

    /// 选集骨架：头部已用列表条目秒显，选集未到
    /// 先占同形态格子，不整块转圈
    private var episodeSkeleton: some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 4)
                .fill(.quaternary)
                .frame(width: 72, height: 12)
            LazyVGrid(
                columns: [GridItem(
                    .adaptive(
                        minimum: appearance
                            .prefersLargeLayout ? 92 : 76),
                    spacing: 10)],
                spacing: 10
            ) {
                ForEach(0..<12, id: \.self) { _ in
                    // 与真格同高 44（旧版 38，到货整组
                    // 长高 6pt 跳版，同步安卓 390 同几何）
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.quaternary)
                        .frame(height: 44)
                }
            }
        }
    }

    @MainActor
    private func loadDetail(force: Bool = false) async {
        detailGeneration += 1
        let generation = detailGeneration
        let target = activeItem
        // 缓存先行：同剧重进/切季返回选集秒显，
        // 后台刷新替换；未命中才走骨架
        let cacheKey = PageDataCache.detailKey(
            moduleId: provider.manifest.id,
            sourceId: target.sourceId,
            title: target.title
        )
        var restoredFromCache = false
        if let cached = PageDataCache.detail(key: cacheKey) {
            drama = cached.drama
            chapters = cached.chapters
            restoredFromCache = true
            alignSeasonSelectionToResume()
            // 缓存命中立刻预热取址，不等详情刷新回来
            // （切源后首播：旧版预热被 detail 刷新串
            // 行挡住，用户点集时只能现取址还与刷新
            // 抢池；去重键保证刷新后同集不重复发）
            warmStartEpisode()
        }
        // 新鲜度守门（181）：缓存命中且 120 秒
        // 内拉过，不再全量重拉；同键在途不并发
        // 第二路。force（重试/空集数）绕过
        if !force,
           DetailLoadGate.inFlight.contains(cacheKey)
            || (restoredFromCache
                && DetailLoadGate.isFresh(cacheKey)) {
            loading = false
            warmStartEpisode()
            scheduleSeasonLookupIfNeeded()
            return
        }
        DetailLoadGate.inFlight.insert(cacheKey)
        defer { DetailLoadGate.inFlight.remove(cacheKey) }
        loading = true
        defer {
            if generation == detailGeneration { loading = false }
        }
        do {
            let result = try await provider.detail(sourceId: target.sourceId)
            // 已切到别的季：旧季详情丢弃，不覆盖新季
            guard generation == detailGeneration else { return }
            errorText = nil
            drama = result.drama
            chapters = result.chapters
            PageDataCache.storeDetail(
                key: cacheKey,
                drama: result.drama,
                chapters: result.chapters
            )
            DetailLoadGate.loadedAt[cacheKey] = Date()
            // 默认停在续播集所在的那一组（Flutter 同）
            alignSeasonSelectionToResume()
        } catch {
            guard generation == detailGeneration else { return }
            // 已有缓存选集时刷新失败静默保留，不报错
            if !restoredFromCache {
                errorText = error.localizedDescription
            }
        }
        // 入口预热（2.2.3）：首集一确定就后台取址
        // 预热，赶在用户点开之前把冷起成本花掉
        warmStartEpisode()
        scheduleSeasonLookupIfNeeded()
    }

    /// 多季查找只做一次（修复轮 30）：切季复用
    /// 结果。延后 2 秒再查，给 detail 与入口
    /// 预热取址让路，不抢模块池
    private func scheduleSeasonLookupIfNeeded() {
        if !shortVideoDetail, !seasonLookupDone {
            seasonLookupDone = true
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await lookupSeasons()
            }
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
        // 外部播放源无流可预热，跳过省一次取址
        guard !provider.manifest.hasOffHostPlayback,
              let index = resumeIndex,
              chapters.indices.contains(index) else { return }
        let key = "\(activeItem.id)|\(index)|\(chapters[index].id)"
        guard warmedStartKey != key else { return }
        // 换集/换季旧预热取消，不与新首播抢优先槽
        warmedTask?.cancel()
        warmedStartKey = key
        warmedAt = Date()
        let chapter = chapters[index]
        let total = chapters.count
        let drama = displayDrama
        let warmProvider = provider
        warmedTask = Task { [self] in
            do {
                let plan = try await warmProvider.resolveMedia(
                    drama: drama,
                    chapter: chapter,
                    index: index,
                    total: total
                )
                guard let request = requestFromPlan(
                    plan,
                    title: "\(drama.title) · \(chapter.episodeLabel)",
                    start: 0
                ) else { return nil }
                PlaybackEngine.warmVariantGate(for: request)
                LocalFileServer.shared.warmProxyFull(for: request)
                // 日记脱敏: 不记剧名, 只留源+集数
                DiaryStore.shared.add(
                    "入口预热：源=\(warmProvider.manifest.id) "
                        + "第 \(chapter.episodeLabel) 集已取址，"
                        + "门控与整流预下已在后台进行"
                )
                return request
            } catch {
                // 静默：点开时正常取址兜底
                return nil
            }
        }
    }

    private func makeEntry(index: Int, position: Double, duration: Double) -> StationHistoryEntry {
        makeEntry(
            drama: displayDrama, chapters: chapters,
            index: index, position: position,
            duration: duration)
    }

    /// 快照版（181）：网页进度回写/截流会话用
    /// 进页时捕获的剧目集表，不读当前页状态，
    /// 切季/页面重算不串集
    private func makeEntry(
        drama: DramaItem, chapters: [ChapterItem],
        index: Int, position: Double, duration: Double
    ) -> StationHistoryEntry {
        var entry = StationHistoryEntry()
        entry.dramaId = drama.id
        entry.source = drama.source.isEmpty ? provider.manifest.id : drama.source
        entry.sourceId = drama.sourceId
        entry.title = drama.title
        entry.coverURL = drama.coverURL
        entry.totalEpisodes = drama.totalEpisodes
        entry.episodeIndex = index
        entry.episodeLabel = chapters.indices.contains(index)
            ? chapters[index].episodeLabel : "\(index + 1)"
        entry.position = position
        entry.duration = duration
        entry.updatedAt = Date()
        entry.platform = drama.platform
        entry.normalizeSourceId()
        entry.normalizePlatform()
        return entry
    }

    /// 组装一次播放会话：进度回调写历史，上下集/选集 handler
    /// 自行推进 session.index 并重新取址；取址失败把原始错误
    /// 写进 session.lastError，播放页会原样透出（不再静默吞掉）。
    private func makeSession(startIndex: Int) -> PlaybackSession {
        // 源不交叉：会话只认当前源，集表/剧目取
        // 进页快照，切季不串到正在播的会话
        let sessionChapters = chapters
        let sessionDrama = displayDrama
        let session = PlaybackSession()
        session.index = startIndex
        // 短视频无上下集/选集条：会话不露集数
        session.canPrevious = !shortVideoDetail && startIndex > 0
        session.canNext = !shortVideoDetail
            && startIndex < sessionChapters.count - 1
        session.displayTitle = displayDrama.title
        // 会话封面用头部实际显示的那张（cover 能力
        // 解析地址优先）：它已在封面缓存里，进播放
        // 首帧前封面衔接能同步命中直显，不必新拉图
        session.coverURL = resolvedCoverURL
            ?? displayDrama.coverURL
        session.episodeLabels = shortVideoDetail
            ? [] : sessionChapters.map(\.episodeLabel)
        session.onProgress = { [self] session, position, duration in
            guard settings.recordHistory else { return }
            let entry = makeEntry(index: session.index, position: position, duration: duration)
            historyStore.record(entry)
        }
        session.onImmediateProgress = { [self] session, position, duration in
            guard settings.recordHistory else { return }
            let entry = makeEntry(index: session.index, position: position, duration: duration)
            historyStore.record(entry, immediate: true)
        }
        // 切集取址失败回滚集号（181）：旧版先推
        // index 再取址，失败后会话停在没播成的
        // 集，进度/选集高亮/连播全串集；失败恢
        // 复原 index/canNext/canPrevious
        let resolveEpisode: (
            PlaybackSession, Int
        ) async -> PlaybackRequest? = { [self] session, target in
            await resolveRequest(
                index: target, startPosition: 0,
                session: session,
                chapters: sessionChapters,
                drama: sessionDrama)
        }
        func switchTo(
            _ session: PlaybackSession, _ target: Int
        ) async -> PlaybackRequest? {
            let oldIndex = session.index
            let oldCanNext = session.canNext
            let oldCanPrevious = session.canPrevious
            session.index = target
            session.canPrevious = target > 0
            session.canNext =
                target < sessionChapters.count - 1
            // 预解析命中（修复轮 25）：切集跳过取址
            if let cached = session.cachedEpisode(target) {
                return cached
            }
            let request = await resolveEpisode(
                session, target)
            if request == nil {
                session.index = oldIndex
                session.canNext = oldCanNext
                session.canPrevious = oldCanPrevious
            }
            return request
        }
        session.onNext = { session in
            let next = session.index + 1
            guard sessionChapters.indices.contains(next)
            else { return nil }
            return await switchTo(session, next)
        }
        session.onPrevious = { session in
            let previous = session.index - 1
            guard sessionChapters.indices.contains(previous)
            else { return nil }
            return await switchTo(session, previous)
        }
        session.onSelectEpisode = { session, index in
            guard sessionChapters.indices.contains(index)
            else { return nil }
            return await switchTo(session, index)
        }
        session.onRefresh = { [self] session in
            // 恢复重取址消费失败反馈（build252）
            await resolveRequest(index: session.index, startPosition: 0, session: session, chapters: sessionChapters, drama: sessionDrama, feedback: session.consumeRecoveryFeedback())
        }
        // 相邻集预解析（修复轮 25）：只取址存缓存，
        // 不推进 index；失败静默（切集时会正常再取），
        // 失败写的 lastError 还原，不污染当前集提示
        session.onPrefetchEpisode = provider.manifest.noPrefetch ? nil : { [self] session, index in
            guard sessionChapters.indices.contains(index),
                  session.cachedEpisode(index) == nil else { return }
            let savedError = session.lastError
            let savedLocked = session.lastLockedEpisode
            if let request = await resolveRequest(
                index: index, startPosition: 0, session: session,
                chapters: sessionChapters, drama: sessionDrama
            ) {
                session.episodeCache[index] = (request, Date())
            } else {
                session.lastError = savedError
                session.lastLockedEpisode = savedLocked
            }
        }
        // build269 共用源画质试点：当前源在勾选集
        // 里才注入；只串行查勾选集的其他源，未勾
        // 选源绝不查不显。共用源没有这部剧（搜索
        // 无同名）/没有这一集/取不到可播流，整组
        // 不返回、清晰度面板不显示。短视频不做
        session.sourceName = provider.manifest.name
        if !shortVideoDetail {
            let store = moduleStore
            let settingsRef = settings
            let currentId = provider.manifest.id
            session.sharedQualityVariants = { session in
                let shared = Set(
                    settingsRef.sharedHistorySources)
                guard shared.contains(currentId) else {
                    return []
                }
                let index = session.index
                guard sessionChapters.indices
                    .contains(index) else { return [] }
                let targetNumber = HistoryResume
                    .episodeNumber(
                        fromLabel: sessionChapters[index]
                            .episodeLabel)
                let titleKey = SharedLibrary
                    .normalizeTitle(sessionDrama.title)
                guard !titleKey.isEmpty else { return [] }
                var result: [PlaybackVariant] = []
                // 串行逐源查，不并行扇出（防风控）；
                // 顺序按勾选表序，结果稳定可预期
                for otherId in settingsRef
                    .sharedHistorySources
                where otherId != currentId
                    && shared.contains(otherId) {
                    guard let other = store
                        .provider(for: otherId),
                          other.manifest.adult != true
                    else { continue }
                    do {
                        let cacheKey = otherId + "|"
                            + titleKey
                        let detail: (drama: DramaItem,
                                     chapters: [ChapterItem])
                        if let cached = SharedQualityDetailCache
                            .shared.get(cacheKey) {
                            detail = cached
                        } else {
                            let page = try await other.search(
                                page: 1,
                                query: sessionDrama.title,
                                timeout: 6)
                            guard let hit = page.items.first(
                                where: {
                                    SharedLibrary
                                        .normalizeTitle($0.title)
                                        == titleKey
                                }) else {
                                DiaryStore.shared.add(
                                    "共用源画质：\(other.manifest.name)"
                                        + " 没有同剧，不显示")
                                continue
                            }
                            detail = try await other
                                .detail(sourceId: hit.sourceId)
                            SharedQualityDetailCache.shared.set(
                                cacheKey, detail.drama,
                                detail.chapters)
                        }
                        let chapters = detail.chapters
                        let targetIndex: Int?
                        if let targetNumber {
                            targetIndex = chapters
                                .firstIndex {
                                    HistoryResume
                                        .episodeNumber(
                                            fromLabel:
                                                $0.episodeLabel)
                                        == targetNumber
                                }
                        } else {
                            targetIndex = chapters.indices
                                .contains(index) ? index : nil
                        }
                        guard let targetIndex else {
                            DiaryStore.shared.add(
                                "共用源画质：\(other.manifest.name)"
                                    + " 没有这一集，不显示")
                            continue
                        }
                        let plan = try await other
                            .resolveMedia(
                                drama: detail.drama,
                                chapter: chapters[targetIndex],
                                index: targetIndex,
                                total: chapters.count)
                        guard plan.lockedInfo == nil,
                              plan.external == nil,
                              plan.isPlayable else {
                            DiaryStore.shared.add(
                                "共用源画质：\(other.manifest.name)"
                                    + " 本集无可播流，不显示")
                            continue
                        }
                        var variants = plan.variants
                            .filter(\.isPlayable)
                            .map { variant in
                                PlaybackVariant(
                                    quality: variant.quality,
                                    url: URL(string: variant.url),
                                    backupUrls: variant
                                        .backupUrls.compactMap {
                                            URL(string: $0)
                                        },
                                    playlistText: variant
                                        .playlistText.isEmpty
                                        ? nil
                                        : variant.playlistText,
                                    headers: variant.headers,
                                    lineName: variant.lineName,
                                    siteId: variant.siteId,
                                    decryptionKeyHex: variant
                                        .decryptionKeyHex,
                                    sourceId: otherId,
                                    sourceName: other
                                        .manifest.name)
                            }
                        if variants.isEmpty {
                            var single = PlaybackVariant()
                            single.quality = plan.quality
                            single.url = URL(string: plan.url)
                            single.backupUrls = plan
                                .backupUrls.compactMap {
                                    URL(string: $0)
                                }
                            single.playlistText = plan
                                .playlistText.isEmpty
                                ? nil : plan.playlistText
                            single.headers = plan.headers
                            single.lineName = plan.lineName
                            single.siteId = plan.siteId
                            single.decryptionKeyHex = plan
                                .decryptionKeyHex
                            single.sourceId = otherId
                            single.sourceName = other
                                .manifest.name
                            if single.isPlayable {
                                variants = [single]
                            }
                        }
                        DiaryStore.shared.add(
                            "共用源画质：\(other.manifest.name)"
                                + " 本集 \(variants.count) 档")
                        result.append(
                            contentsOf: variants)
                    } catch {
                        // 查不到/失败整组不显示，不打扰
                        // 正在播的本源
                        DiaryStore.shared.add(
                            "共用源画质：\(other.manifest.name)"
                                + " 查询失败，不显示")
                        continue
                    }
                }
                return result
            }
        }
        // 弹幕数据源：模块声明弹幕能力才注入（与原版一致——
        // 弹幕只对有弹幕数据的源可用，其余源渲染层保持空）
        if provider.supportsDanmaku {
            session.danmakuProvider = provider
            let drama = sessionDrama
            let allChapters = sessionChapters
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

    /// 截流会话共享状态（181）：最新原生进度
    /// （回网页续播点）、刷新恢复计数、回网页
    /// 兜底是否已呈现（防恢复链重复触发）
    private final class CapturedBox {
        var latestPosition = 0.0
        var refreshAttempts = 0
        var webFallbackPresented = false
        /// 本地流取流账：同集只重取一次、重取同
        /// 址不重播，之后按契约回网页线
        var localTracker = LocalStreamFallbackTracker()
    }

    /// 组装网页播放目标（181）：预期时长、网页
    /// 进度回写、截流切原生三件套统一装配，
    /// 详情点播/截流选集/原生失败回网页共用
    private func makeWebTarget(
        plan: MediaPlan, ext: ExternalPlayback,
        drama: DramaItem, chapters: [ChapterItem],
        index: Int, start: Double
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
        // 预期时长（181）：计划 durationMs 优先，
        // 同集历史时长次之，剧目时长文案兜底
        let old = historyStore.entry(forDramaId: drama.id)
        // 源预期时长（198）可信时不被计划/历史
        // 覆盖：源 chapter 真值优先于文案估算
        // 202：只认 >420 可信预期。计划/历史
        // 时长可能是分段值（优酷 196 秒），旧版
        // 拿它覆盖源预期后 effectiveExpected
        // 判不可信归零，截流报无预期佐证。逐个
        // 候选取第一个 >420，都不可信留 0
        if target.expectedDuration <= 420 {
            let planDur = Double(plan.durationMs) / 1000
            let histDur = old?.episodeIndex == index
                ? (old?.duration ?? 0) : 0
            let textDur = WebPlaybackTarget
                .parseDurationText(drama.durationText)
            target.expectedDuration =
                [planDur, histDur, textDur]
                    .first { $0 > 420 } ?? 0
        }
        // 网页进度回写历史（181）：截不到留网页
        // 播时进度也进历史，关页续播不丢
        target.onWebProgress = { [self] position, duration in
            guard settings.recordHistory else { return }
            historyStore.record(makeEntry(
                drama: drama, chapters: chapters,
                index: index, position: position,
                duration: duration))
        }
        target.onCaptured = { [self] request in
            let session = makeCapturedSession(
                drama: drama, chapters: chapters,
                startIndex: index,
                start: request.startPosition)
            // 单 cover 先撤网页页再呈现原生页，
            // 避免 item 身份直换呈现位卡死
            detailLaunch = nil
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 0.4
            ) {
                guard detailLaunch == nil else { return }
                detailLaunch = .player(PlayerLaunch(
                    request: request, session: session,
                    initialResolve: nil))
            }
        }
        // 集表与切集（223）：网页层选集/上下集/
        // 自动连播按集号重走 resolveMedia 再经
        // 本函数装配新 target（预期时长/进度
        // 回写/截流/集表全带上，cookie 库按
        // moduleId 不变）。已在网页线就留在网页
        // 线切集，不每集重走 localStream——点集
        // 那次本地流已经没成，连播中途横跳原生
        // 只会打断观看；想回本地线关页重进即可。
        // 切集起始 0 同原生 switchCaptured 口径，
        // 不预取邻集（防风控，每集一次请求）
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
                        "网页切集无 external：源没给"
                            + "网页播放地址，留在本集")
                    return .failed(
                        "这一集源没给网页播放地址")
                }
                guard let next = makeWebTarget(
                    plan: plan, ext: ext, drama: drama,
                    chapters: chapters,
                    index: targetIndex, start: 0)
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

    /// 原生页切回网页页（181）：先撤播放页，
    /// 延迟呈现网页页；lastWebTarget 在呈现前
    /// 才写，播放页 onDismiss 不会把新网页目标
    /// 的会话回传提前消费掉
    private func presentWebAfterPlayer(
        _ target: WebPlaybackTarget
    ) {
        detailLaunch = nil
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.45
        ) {
            guard detailLaunch == nil else { return }
            lastWebTarget = target
            detailLaunch = .web(target)
        }
    }

    /// 截流后选集/连播/刷新取址（181）：重走
    /// resolveMedia——源回流地址直接原生播，
    /// 回 external 则切回网页页重新截流（旧版
    /// 直接清空 handler，选集/连播/刷新全没）。
    /// 返回 (请求, 是否已切网页)；都无 = 失败，
    /// 调用方回滚集号
    private func resolveCapturedEpisode(
        drama: DramaItem, chapters: [ChapterItem],
        index: Int, start: Double,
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
                // 211 学红果：选集/连播/刷新同样
                // 先 localStream 本地播，失败才
                // 回网页线（优酷网页备选）。
                // 本轮补契约的另一半（fallback:
                // "web"、只重取一次）：旧版刷新时
                // 无条件再取流，源缓存原样回同一
                // 批死地址重播，主人就空转在本地
                // 页。现在记账把关——同集取满两
                // 次、或重取全是已失败地址，就不
                // 再交给引擎，落到下面的网页线
                // （同集同进度，start 原样带过去）
                var webReason = allowLocalStream
                    ? "本地取流未成" : "失败页回网页"
                if allowLocalStream,
                   box?.localTracker.canFetch(
                       index: index) == false {
                    webReason = "本地流重取一次后仍全线失败"
                } else if allowLocalStream,
                   chapters[index].webTrialOnly {
                    // 236 同点集口径：试看集切集/
                    // 刷新也不串行取流，直达官方页
                    webReason = "试看集直达官方页"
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
                    plan: plan, ext: ext, drama: drama,
                    chapters: chapters, index: index,
                    start: start)
                else {
                    session.lastError =
                        "源没有返回可打开的播放地址"
                    return (nil, false)
                }
                session.lastError = "正在打开网页播放…"
                DiaryStore.shared.add(
                    "本地流回网页线：第 "
                        + "\(chapters[index].episodeLabel) 集"
                        + " 原因=\(webReason)"
                        + " 进度=\(Int(start))秒原样带过去")
                presentWebAfterPlayer(target)
                return (nil, true)
            }
            guard let request = requestFromPlan(
                plan,
                title: "\(drama.title) · "
                    + chapters[index].episodeLabel,
                start: start,
                sourceId: provider.manifest.id,
                platformId: drama.platform)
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
    /// 连播/刷新全部保留（走 resolveCaptured
    /// Episode 回网页重新截流），不再清空；
    /// 原生播放反复失败时 onRefresh 第 3 次切
    /// 回网页兜底（前两次留给引擎备用线路/
    /// 换档恢复），不卡在原生失败页
    private func makeCapturedSession(
        drama: DramaItem, chapters: [ChapterItem],
        startIndex: Int, localStream: Bool = false,
        start: Double = 0,
        seedLocalRequest: PlaybackRequest? = nil
    ) -> PlaybackSession {
        let session = makeSession(startIndex: startIndex)
        session.index = startIndex
        session.canPrevious = startIndex > 0
        session.canNext = startIndex < chapters.count - 1
        session.displayTitle = drama.title
        session.episodeLabels = chapters.map(\.episodeLabel)
        let box = CapturedBox()
        // 续播点先进账：流一秒没播出来就全线失败
        // 时 onProgress 不会来，旧版回网页进度归
        // 零。点集那次取流也补进本地流账，失败后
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
                    drama: drama, chapters: chapters,
                    index: target, start: 0,
                    session: session, box: box)
            if request != nil {
                box.refreshAttempts = 0
                box.webFallbackPresented = false
                // 新集进度从零算，别把上一集的位置
                // 带进新集的回网页续播点
                box.latestPosition = 0
            }
            if request == nil, !presentedWeb {
                // 取址失败回滚集号（181）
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
            // 回网页；localStream 会话流过期/403
            // 首次刷新即重取流，失败回网页
            let localActive = localStream
                || box.localTracker.isActive(
                    index: session.index)
            guard box.refreshAttempts
                    >= (localActive ? 1 : 3),
                  !box.webFallbackPresented
            else { return nil }
            let (request, presentedWeb) =
                await resolveCapturedEpisode(
                    drama: drama, chapters: chapters,
                    index: session.index,
                    start: box.latestPosition,
                    session: session, box: box,
                    feedback: session
                        .consumeRecoveryFeedback())
            if presentedWeb {
                box.webFallbackPresented = true
                DiaryStore.shared.add(
                    "原生播放反复失败，切回网页播放兜底")
            }
            return request
        }
        // 预解析不注入：external 源预取等于提前
        // 发取流请求，防风控不做
        session.onPrefetchEpisode = nil
        // 播放器线回网页接口接线（181 合并核验）：
        // 本会话已有原生选集/连播/刷新 handler，
        // 播放页只在 handler 为 nil 时走
        // onEpisodeWebFallback，不与 switchCaptured
        // 重复触发；onWebFallback 给失败页「回网
        // 页播放」钮用。两路都重走 resolveCaptured
        // Episode：回 external 呈现网页重新截流，
        // 回流地址则重新呈现原生页（播放页已被
        // 按钮 dismiss，不能只回请求无人装载）
        let presentFallback: (
            PlaybackSession, Int, Double, Bool
        ) -> Void = { [self] session, target, start, allowLocal in
            Task { @MainActor in
                let (request, presentedWeb) =
                    await resolveCapturedEpisode(
                        drama: drama, chapters: chapters,
                        index: target, start: start,
                        session: session, box: box,
                        allowLocalStream: allowLocal)
                if presentedWeb { return }
                if let request {
                    session.index = target
                    session.canPrevious = target > 0
                    session.canNext =
                        target < chapters.count - 1
                    detailLaunch = nil
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + 0.45
                    ) {
                        guard detailLaunch == nil
                        else { return }
                        detailLaunch = .player(
                            PlayerLaunch(
                                request: request,
                                session: session,
                                initialResolve: nil))
                    }
                } else {
                    showMessage(session.lastError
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

    private func resolveRequest(
        index: Int, startPosition: Double, session: PlaybackSession,
        chapters: [ChapterItem], drama: DramaItem,
        feedback: (forceRefresh: Bool,
                   failedSiteId: String,
                   failedLineName: String)? = nil
    ) async -> PlaybackRequest? {
        guard chapters.indices.contains(index) else { return nil }
        do {
            let plan = try await provider.resolveMedia(
                drama: drama,
                chapter: chapters[index],
                index: index,
                total: chapters.count,
                forceRefresh: feedback?.forceRefresh
                    ?? false,
                failedSiteId: feedback?.failedSiteId
                    ?? "",
                failedLineName: feedback?.failedLineName
                    ?? ""
            )
            // 锁集计划不装载：先判 lockedInfo 写会话
            // 并返回 nil（带 url 也不当正常计划播；
            // 只在此写一次，catch 不重复写）
            if let locked = plan.lockedInfo {
                session.lastLockedEpisode = locked
                session.lastError = "该集已锁定"
                return nil
            }
            guard let request = requestFromPlan(
                plan,
                title: "\(drama.title) · \(chapters[index].episodeLabel)",
                start: startPosition,
                sourceId: provider.manifest.id,
                platformId: drama.platform
            ) else {
                session.lastError = "模块没有返回可播放地址"
                return nil
            }
            return request
        } catch {
            session.lastError = error.localizedDescription
            session.lastLockedEpisode = error.lockedEpisodeInfo
            return nil
        }
    }

    /// 播放计划 → 播放请求：地址型与播放列表文本型都可播
    /// （文本型经播放引擎的资源代理在本地合成），全部画质
    /// 变体随请求带走，供清晰度切换与备用线路恢复使用。
    private func requestFromPlan(
        _ plan: MediaPlan, title: String, start: Double,
        sourceId: String? = nil, platformId: String = ""
    ) -> PlaybackRequest? {
        // 锁集计划带 url 也不组装请求（预热/取址
        // 共用此口，锁集信息由调用方写会话）
        guard plan.lockedInfo == nil, plan.external == nil,
              plan.isPlayable else { return nil }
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
                lineName: variant.lineName,
                siteId: variant.siteId,
                decryptionKeyHex: variant.decryptionKeyHex,
                sourceId: sourceId ?? provider.manifest.id,
                sourceName: provider.manifest.name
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
            lineName: plan.lineName,
            siteId: plan.siteId,
            sourceId: sourceId ?? provider.manifest.id,
            platformId: platformId,
            expectedDuration: Double(plan.durationMs) / 1000,
            decryptionKeyHex: plan.decryptionKeyHex
        )
        // 403 主机避让在组装处先行：继续播放/切集
        // 取址拿到计划即避开近期 403 主机、优先
        // 备用其他主机（引擎 load 另有兜底）
        .applyingHost403Preference(logContext: "详情页起播")
    }

    /// 标记取址在途（带开始时刻，供卡死自愈
    /// 判定），返回本次代次 token 供收尾对号
    @discardableResult
    private func beginResolving(index: Int) -> Int {
        resolvingToken += 1
        resolvingIndex = index
        resolvingSince = Date()
        return resolvingToken
    }

    /// 清取址标记：index 与 token 都对号才清，
    /// 旧任务迟到收尾不许把同集新一次的标记
    /// 误清（只比 index 时同集重取会被误清）
    private func endResolving(index: Int, token: Int) {
        guard resolvingIndex == index,
              resolvingToken == token else { return }
        resolvingIndex = nil
        resolvingSince = nil
    }

    /// 防连点守卫（继续播放无反应修复）：取址
    /// 在途返回 false 并给可见提示，不再静默
    /// 吞点按；标记超过 60 秒视为上次取址挂死
    /// （20 秒时慢取址还在途就自愈放行，会并发
    /// 第二路 resolveMedia），自愈清掉放行本次，
    /// 不永久锁死播放按钮
    private func resolvingGateAllowsPlay() -> Bool {
        guard let busy = resolvingIndex else { return true }
        if let since = resolvingSince,
           Date().timeIntervalSince(since) > 60 {
            DiaryStore.shared.add(
                "点播放：上次取址标记已卡 "
                    + "\(Int(Date().timeIntervalSince(since))) 秒"
                    + "（第 \(busy + 1) 集），自愈清掉放行")
            resolvingIndex = nil
            resolvingSince = nil
            // 代次作废：被自愈的那次任务迟到收尾
            // 不许再清后续标记
            resolvingToken += 1
            return true
        }
        showMessage("正在处理，请稍候")
        DiaryStore.shared.add(
            "点播放被防连点拦下：第 \(busy + 1) 集取址在途")
        return false
    }

    private func play(
        chapter: ChapterItem, index: Int,
        startPosition: Double? = nil
    ) {
        Haptics.tap()
        // 已有全屏呈现（播放页/网页播放未关）不
        // 再叠第二路：继续播放连点/呈现未落定时
        // 第二次点按只提示，不并发取址/呈现
        guard detailLaunch == nil else {
            showMessage("正在打开，请稍候")
            DiaryStore.shared.add("点播放被拦：已有播放呈现")
            return
        }
        // 点按先留痕：之后无论被哪道守卫拦下，
        // 日记都能分清「没点到」还是「点了被拦」
        DiaryStore.shared.add(
            "点播放按钮：源=\(provider.manifest.id) "
                + "第 \(chapter.episodeLabel) 集"
                + (chapter.paidBadge.isEmpty
                   ? "" : "（\(chapter.paidBadge)）"))
        // 源不交叉：锁集只提示已锁定，不去别的源
        // 找同剧；播放路径零弹窗、不弹解锁。例外：
        // 网页播放源（爱优腾）会员集同样进官方网页，
        // 权益由官方页决定，宿主不先拦死
        // 230 点 SVIP 集先给反馈，231 加密集即提示
        // （日记 585：新 VIP/SVIP 集腾讯 DRM 加密，
        // iPhone 网页官方仅试看约 5 分钟、SVIP 无
        // 试看，70013069.4 类）：源标 webTrialOnly
        // 或 SVIP 徽标的集，点下先说清再进官方页，
        // 不让主人等几十秒才发现。提示后仍进官方
        // 页，权益由官方决定，宿主不先拦死、不绕
        // DRM。普通 VIP 集不提示——主攻身份预热认
        // 登录出高画质正片（主人定 SVIP 不看没事）
        if (chapter.webTrialOnly
                || chapter.paidBadge == "SVIP"),
           provider.manifest.hasOffHostPlayback {
            let notice = chapter.playbackNotice.isEmpty
                ? "该集需 SVIP，腾讯加密集在 iPhone 网页官方可能仅试看或无试看"
                : chapter.playbackNotice
            showMessage(notice)
            DiaryStore.shared.add(
                "点加密/试看集：已即时提示，继续进官方页")
        }
        if !chapter.paidBadge.isEmpty,
           !provider.manifest.hasOffHostPlayback {
            showMessage("该集已锁定")
            DiaryStore.shared.add("点播放被拦：该集已锁定")
            return
        }
        // 防连点：取址在途不并发第二集，后到覆盖；
        // 被拦给提示、卡死自愈（见守卫注释）
        guard resolvingGateAllowsPlay() else { return }
        // 外部/内嵌网页播放源（爱优腾）：先取址判
        // external/web，命中带官方播放页地址就全屏
        // 内嵌无感播放（与登录共用 cookie 库、已登
        // 录会员画质，官方 App 深链只作页内兜底按
        // 钮）；只有深链没网页才跳官方 App；源回流
        // 地址时照常走下面的宿主播放页
        if provider.manifest.hasOffHostPlayback {
            // 捕获条目对号：取址期间切季，旧季结果
            // 不许在新季页面弹播放/写历史/出提示
            let itemId = activeItem.id
            let drama = displayDrama
            let total = chapters.count
            let token = beginResolving(index: index)
            Task { @MainActor in
                defer { endResolving(index: index, token: token) }
                do {
                    let plan = try await provider.resolveMedia(
                        drama: drama, chapter: chapter,
                        index: index, total: total)
                    // 呈现前验 resolving token 仍是
                    // 自己：自愈放行后第二路已接管时，
                    // 本路迟到结果不许再呈现/写历史
                    guard activeItem.id == itemId,
                          resolvingToken == token,
                          resolvingIndex == index,
                          detailLaunch == nil else { return }
                    if plan.lockedInfo != nil {
                        showMessage("该集已锁定")
                        return
                    }
                    guard let ext = plan.external else {
                        // 网页播放源没回 external 又没
                        // 流地址：不进原生播放页报「没
                        // 有可播放的地址」，原地提示
                        if plan.url.isEmpty,
                           plan.playlistText.isEmpty {
                            showMessage(
                                "源没有返回可打开的播放地址")
                            DiaryStore.shared.add(
                                "网页播放源取址无 external "
                                + "无流地址，已拦下不进原生页")
                            return
                        }
                        playInHost(chapter: chapter, index: index,
                                   startPosition: startPosition)
                        return
                    }
                    if settings.recordHistory {
                        let old = historyStore.entry(
                            forDramaId: displayDrama.id)
                        let sameEpisode = old?.episodeIndex == index
                        historyStore.record(makeEntry(
                            index: index,
                            position: sameEpisode
                                ? (old?.position ?? 0) : 0,
                            duration: sameEpisode
                                ? (old?.duration ?? 0) : 0),
                            immediate: true)
                    }
                    let platformSuffix = ext.platform.isEmpty
                        ? "" : "（\(ext.platform)）"
                    let qualitySuffix = ext.qualityLabel.isEmpty
                        ? "" : " \(ext.qualityLabel)"
                    let routeSuffix = ext.route.isEmpty
                        ? "" : " 路线\(ext.route)"
                    var webDiary =
                        "本地/网页播放取址：源=\(provider.manifest.id) "
                    webDiary +=
                        "第 \(chapter.episodeLabel) 集"
                    webDiary += platformSuffix
                    webDiary += qualitySuffix
                    webDiary += routeSuffix
                    DiaryStore.shared.add(webDiary)
                    // 截流续播点：显式 startPosition
                    // 优先，否则同集未看完历史进度
                    let oldEntry = historyStore.entry(
                        forDramaId: drama.id)
                    let webStart = startPosition
                        ?? ((oldEntry?.episodeIndex == index
                             && oldEntry?.finished == false)
                            ? (oldEntry?.position ?? 0) : 0)
                    // 211 学红果：点集先 localStream
                    // 源认 VIP 取流本地播，成功进
                    // 本地播放器（选集/连播/刷新走
                    // captured 会话），失败回网页线
                    // （优酷同样先本地、网页备选）
                    // 236 试看线直达：源已标
                    // webTrialOnly（DRM 加密集）时
                    // 本地取流注定 drm/no-stream
                    // （日记 585 第 9/10 集串行白等
                    // 0.4-2 秒+一次官方请求），跳过
                    // refreshVip+getinfo 直接进官方
                    // 页播试看部分；普通集照旧先本地
                    if chapter.webTrialOnly {
                        DiaryStore.shared.add(
                            "试看集直达官方页：跳过本地"
                                + "取流串行等待 平台="
                                + ext.platform)
                    }
                    var localAttempt: PlaybackRequest?
                    if !chapter.webTrialOnly {
                        localAttempt = await LocalStreamPlayback
                        .attempt(
                            provider: provider, ext: ext,
                            drama: drama, chapter: chapter,
                            index: index,
                            title: "\(drama.title) · "
                                + chapter.episodeLabel,
                            start: webStart)
                    }
                    if let local = localAttempt {
                        guard activeItem.id == itemId,
                              resolvingToken == token,
                              resolvingIndex == index,
                              detailLaunch == nil
                        else { return }
                        let session = makeCapturedSession(
                            drama: drama,
                            chapters: chapters,
                            startIndex: index,
                            localStream: true,
                            start: webStart,
                            seedLocalRequest: local)
                        detailLaunch = .player(
                            PlayerLaunch(
                                request: local,
                                session: session,
                                initialResolve: nil))
                        return
                    }
                    guard activeItem.id == itemId,
                          resolvingToken == token,
                          resolvingIndex == index,
                          detailLaunch == nil else { return }
                    // 统一装配（181）：预期时长/网页
                    // 进度回写/截流会话选集连播刷新
                    // 全保留，不再清空 handler
                    if let target = makeWebTarget(
                        plan: plan, ext: ext, drama: drama,
                        chapters: chapters, index: index,
                        start: webStart) {
                        lastWebTarget = target
                        detailLaunch = .web(target)
                    } else if let app = ext.appURL {
                        _ = await UIApplication.shared.open(app)
                    } else {
                        showMessage(ext.message.isEmpty
                            ? "源没有返回可打开的播放地址"
                            : ext.message)
                    }
                } catch {
                    if activeItem.id == itemId {
                        showMessage(error.localizedDescription)
                    }
                }
            }
            return
        }
        playInHost(chapter: chapter, index: index,
                   startPosition: startPosition)
    }

    private func playInHost(
        chapter: ChapterItem, index: Int,
        startPosition: Double? = nil
    ) {
        // 第二道守门：网页取址回落/直达都查呈现位
        guard detailLaunch == nil else {
            showMessage("正在打开，请稍候")
            return
        }
        let playDrama = displayDrama
        errorText = nil
        // 续播点（对齐 Flutter _startAt）：显式传入优先；
        // 否则只有「正是历史里那一集（按集号比对）且没看完」
        // 才带进度，其余从头播
        var start = startPosition ?? 0
        if startPosition == nil,
           let entry = historyEntry, !entry.finished,
           HistoryResume.episodeNumber(
               fromLabel: chapter.episodeLabel)
               == entry.episodeNumber {
            start = entry.position
        }
        // 入口留痕（修复轮 32）：继续播放白屏定位——
        // 点按先记一条，之后播放页打开、取址开始各有
        // 一条，三条一对就知道冻在哪一段
        DiaryStore.shared.add(
            "点播放：源=\(provider.manifest.id) 第 \(chapter.episodeLabel) 集"
                + "，续播点 \(safeSecondsInt(start)) 秒"
        )
        let session = makeSession(startIndex: index)
        // 延迟首播（修复轮 26）：先进播放页再取址——
        // 旧版在详情页等 resolveMedia 完才推页，取址
        // 几秒就原地卡几秒（2.0.9 真机「点继续播放会
        // 卡顿，然后才进入播放界面」）；占位请求只带
        // 标题/续播点、不装载，取址挪进页内做
        let placeholder = PlaybackRequest(
            url: nil,
            title: shortVideoDetail
                ? displayDrama.title
                : "\(displayDrama.title) · \(chapter.episodeLabel)",
            startPosition: start,
            sourceId: provider.manifest.id
        )
        // 入口预热命中：同集且预热未过期（180 秒）
        // 直接等/用同一取址任务，不重复 resolveMedia；
        // 预热失败或过期才走正常取址
        let warmKey = "\(activeItem.id)|\(index)|\(chapter.id)"
        let warmTask = warmedStartKey == warmKey ? warmedTask : nil
        let warmAt = warmedAt
        let resolve: () async -> PlaybackRequest? = {
            if let warmTask, let warmAt,
               Date().timeIntervalSince(warmAt) < 180,
               var warmed = await warmTask.value {
                warmed.startPosition = start
                DiaryStore.shared.add("点播放·复用入口预热取址")
                return warmed
            }
            do {
                let plan = try await provider.resolveMedia(
                    drama: playDrama,
                    chapter: chapter,
                    index: index,
                    total: chapters.count
                )
                // 锁集计划不装载：写会话返回 nil，
                // 带 url 也不当正常计划播（不双写）
                if let locked = plan.lockedInfo {
                    session.lastLockedEpisode = locked
                    session.lastError = "该集已锁定"
                    return nil
                }
                guard let resolved = requestFromPlan(
                    plan,
                    title: "\(displayDrama.title) · \(chapter.episodeLabel)",
                    start: start,
                    sourceId: provider.manifest.id,
                    platformId: playDrama.platform
                ) else {
                    session.lastError = "模块没有返回可播放地址"
                    return nil
                }
                return resolved
            } catch {
                session.lastError = error.localizedDescription
                session.lastLockedEpisode = error.lockedEpisodeInfo
                return nil
            }
        }
        // 单次写入启动值并呈现（修复轮 34）：请求/会话/
        // 取址闭包同属一个值，封面内容不再靠 if let 读
        // 另一个状态；打开留痕（修复轮 33）保留，与
        // PlayerPage 创建/打开两行成链二分白屏卡点
        detailLaunch = .player(PlayerLaunch(
            request: placeholder, session: session,
            initialResolve: resolve
        ))
        DiaryStore.shared.add("点播放·已请求打开播放页")
    }



    private func enqueueDownload(chapter: ChapterItem, index: Int) async {
        if provider.manifest.hasOffHostPlayback {
            showMessage("该源在官方页面播放，不支持下载")
            return
        }
        // VIP 集与「默认包含 VIP 集」偏好（原版批量选集同语义）：
        // 章节标记 vip 且偏好未开时不入队，只提示
        if (chapter.raw["vip"] as? Bool) == true,
           !downloadPreferences.includeVip {
            showMessage("第 \(chapter.episodeLabel) 集是 VIP 集，"
                + "未加入下载（可在「我的 → 下载」打开默认包含 VIP 集）")
            return
        }
        // 入队在途不并发第二集（旧版直接覆盖
        // resolvingIndex，先到的收尾会清掉后到
        // 的标记）；被拦给提示不静默
        guard resolvingGateAllowsPlay() else { return }
        // 捕获条目/剧目对号：入队期间切季，任务
        // 照常按旧季入队，但提示不许串到新季；
        // 失败走底部 toast（旧版写顶部 errorText，
        // 用户在底部选集区根本看不见）
        let itemId = activeItem.id
        let drama = displayDrama
        let total = chapters.count
        let token = beginResolving(index: index)
        defer { endResolving(index: index, token: token) }
        do {
            _ = try await downloads.enqueueStation(
                provider: provider,
                drama: drama,
                chapter: chapter,
                index: index,
                total: total
            )
            if activeItem.id == itemId,
               resolvingToken == token {
                showMessage(
                    "已加入下载：第 \(chapter.episodeLabel) 集（在「下载」页看进度）")
            }
        } catch {
            if activeItem.id == itemId,
               resolvingToken == token {
                showMessage("下载入队失败：\(error.localizedDescription)")
            }
        }
    }
}

/// 秒数 → m:ss / h:mm:ss（与 Flutter 版 _clock 同格式）
func clockText(_ seconds: Double) -> String {
    // 非有限/超大秒数不崩（181 合并核验）
    let total = safeSecondsInt(seconds.rounded())
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let rest = total % 60
    func two(_ part: Int) -> String { String(format: "%02d", part) }
    return hours > 0
        ? "\(hours):\(two(minutes)):\(two(rest))"
        : "\(two(minutes)):\(two(rest))"
}
