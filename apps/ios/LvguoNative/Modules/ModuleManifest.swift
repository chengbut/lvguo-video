import Foundation

/// 模块清单：与 Go 核心 `ModuleManifest`（native/core/module_loader.go）同构。
/// 模块包 = zip（manifest.json + main.js，位于包根目录或唯一一层文件夹内），
/// 安装后落盘为 modules/<id>/manifest.json + main.js（见 ModuleStore）。
struct ModuleManifest: Equatable {
    var id: String = ""
    var name: String = ""
    var version: String = ""
    var runtime: String = ""
    var api: Int = 0
    var hosts: [String] = []
    /// 私有 NAS 放行（build268）：清单显式声明
    /// insecureHosts 的精确主机（须同时在 hosts
    /// 内），宿主允许其 http 带登录凭据请求与
    /// https 自签证书；未声明主机口径不变，
    /// 公开源不得声明（上架校验另行把关）。
    var insecureHosts: [String] = []
    func allowsInsecureHost(_ host: String) -> Bool {
        allowsHost(host) && insecureHosts.contains {
            $0.lowercased() == host.lowercased()
        }
    }
    var capabilities: [String] = []
    /// 榜单板声明（模块仓库全适配）：manifest.rankings
    /// 数组，每项 {id, name, description}；未声明
    /// rankings 能力时宿主不展示（与安卓 rankingBoards
    /// 同口径，解析本身不设门控）
    var rankings: [ModuleRanking] = []
    /// 首页连续推荐流声明（网飞猫 1.0.2 起）：
    /// continuousFeed=false 表示源只提供网格浏览、
    /// 不提供推荐流，宿主首页强制网格、不给推荐流
    /// 选项；缺失（旧模块未声明）为 nil，按可推荐
    /// 流处理，不改变既有源的首页呈现
    var continuousFeed: Bool? = nil
    /// 源声明只网格、无推荐 tab/推荐流
    var gridOnlyHome: Bool { continuousFeed == false }
    /// 源声明不预拉（manifest noPrefetch 或能力
    /// noPrefetch）：宿主不预拉相邻分类/下一页，
    /// 尊重源防封口径，不额外打官方接口
    var noPrefetch: Bool = false
    /// 加密封面协议（216 manifest.coverCrypto）：
    /// 官方图床只下发密文的源声明官方公开协议，
    /// 宿主按图片域注册后 CoverLoader 解密
    var coverCrypto: CoverCryptoProtocol? = nil
    /// Go 侧为 *bool：缺失即校验失败，原生侧用 Optional 保留这一语义
    var adult: Bool? = nil
    var mediaAuthPaths: [String] = []
    /// 登录入口命令（修复轮 20 条目 8，可选，缺失/空串即无
    /// 入口）：非空表示模块在资源页声明了一个登录入口，
    /// 值是点按时经既有 account(command, payload) 通道交
    /// 给模块的命令名。登录页与登录流程归模块自身，宿主
    /// 只预留入口——不提供第三方账号凭据输入框、不收集
    /// 不存储任何第三方账号密码或令牌
    var loginEntry: String = ""

    /// 是否声明了登录入口（资源页模块卡片据此决定是否
    /// 显示「模块登录」按钮）
    var hasLoginEntry: Bool { !loginEntry.isEmpty }

    /// 历史同步命令（修复轮 35，可选，缺失/空串即无同
    /// 步）：非空表示模块能经 account 通道返回账号的观
    /// 看历史，宿主在「我的」页登录区提供「同步历史」，
    /// 拿到返回数组后合并进本地历史。数据格式与合并规
    /// 则在宿主侧（ModuleHistorySync），模块只负责按自
    /// 己的账号体系产出记录；宿主不读模块账号凭据
    var historySyncEntry: String = ""
    /// 短视频模式声明（抖音 1.0.13）：manifest.
    /// shortVideoMode {settingKey, default, homeFeed,
    /// entry, actions} + settings 开关项。宿主只呈现：
    /// 开关开时首页固定 homeFeed 分类推荐流，右侧栏/
    /// 评论/作者页动作经 accountEntry 交模块
    var shortVideoSettingKey: String = ""
    var shortVideoDefault: Bool = false
    var shortVideoHomeFeed: String = ""
    var shortVideoActions: [String] = []
    /// manifest.settings 开关项（源设置，宿主渲染）
    var settingItems: [ModuleSettingItem] = []
    /// 多账号源源配套：externalPlayback（resolveMedia
    /// 回官方 App/网页跳转而非流地址）与 multiAccount
    /// （一个源多个平台账号同时登录）。manifest 可写
    /// externalPlayback:{entry} / multiAccount:{accounts:
    /// [{id|platform,name|label}]}，也可只声明能力名，
    /// 账号槽位再由 status.accounts 给出
    var externalPlaybackEntry: String = ""
    /// webPlayback：resolveMedia 回官方播放页地址，
    /// 宿主内嵌网页无感播放（与登录共用模块持久化
    /// cookie 库），不跳官方 App/浏览器
    var webPlaybackEntry: String = ""
    var accountSlots: [ModuleAccountSlot] = []
    /// 单账号声明（193 三源拆分）：manifest
    /// account{slotCount:1} 或 multiAccount
    /// {enabled:false,slots:[单槽]} 解析时置真；
    /// capabilities 含 singleAccount 同认。
    /// enabled:false 绝不判 multi
    var declaredSingleAccount: Bool = false
    var hasExternalPlayback: Bool {
        capabilities.contains("externalPlayback")
            || !externalPlaybackEntry.isEmpty
    }
    var hasWebPlayback: Bool {
        capabilities.contains("webPlayback")
            || !webPlaybackEntry.isEmpty
    }
    /// 网页原生化提示（多账号源 1.0.3 webNativeHints）：
    /// resolveMedia 的 webPlayback.nativeHints 宿主
    /// 已消费（藏边框/最高清/全屏/预连接/只注入
    /// cookie 不探活）；未声明的源回 hints 也照常
    /// 消费，能力登记主要防未知能力日记刷屏
    var hasWebNativeHints: Bool {
        capabilities.contains("webNativeHints")
    }
    /// 无边框播放路线（多账号源 1.0.4
    /// borderlessPlayback）：resolveMedia 主 url 切
    /// 官方 embed/lite，route/borderless 标明路线，
    /// fallbackUrl/originalPageUrl 留原官方播放页
    /// 供宿主失败回退；未声明的源 payload 带
    /// route/fallback 不认回退（防串路线），主 url
    /// 照常打开；hints 内 borderless 仍作安全
    /// 信号清藏边框，防 embed 控件被误藏
    var hasBorderlessPlayback: Bool {
        capabilities.contains("borderlessPlayback")
    }
    /// 登录二维码提示（多账号源 1.0.5 qrLoginHints）：
    /// loginPage.qrHints/loginQrHints 给登录入口/
    /// 扫码切换/二维码/刷新选择器，宿主登录页注入
    /// 自动调出二维码放大居中、只观察 DOM/cookie
    /// 判成功绝不探活；未声明能力的源回 hints
    /// 也不注入（防任意源借登录页自动点按）
    var hasQrLoginHints: Bool {
        capabilities.contains("qrLoginHints")
    }
    /// 先认 VIP（多账号源 1.1.6 vipStatus/
    /// memberStatus）：status/playback 带
    /// vip/member 对象，unknown 不猜不探活
    var hasVipSelfHealQuery: Bool {
        capabilities.contains("vipSelfHealQuery")
    }
    var hasVipStatus: Bool {
        capabilities.contains("vipStatus")
            || capabilities.contains("memberStatus")
    }
    /// 固定设备指纹（1.1.6
    /// fixedDeviceFingerprint）：三端共用同一
    /// deviceId/UA/语言/时区/视口，只占一个
    /// 网页终端名额，宿主不生成不轮换
    var hasFixedDeviceFingerprint: Bool {
        capabilities.contains("fixedDeviceFingerprint")
    }
    /// 官方播放信息（1.1.6
    /// officialPlaybackInfo）：resolveMedia 带
    /// playbackInfo/localPlayback/officialPlayback
    /// 给宿主本地 WebView 官方原页播放
    var hasOfficialPlaybackInfo: Bool {
        capabilities.contains("officialPlaybackInfo")
            || capabilities.contains("originalPagePlayback")
            || capabilities.contains("memberPlayback")
    }
    /// 点集走取址判 external/web 的源（不进宿主
    /// 播放器、无流可预热、不可下载）
    var hasLocalStreamPlayback: Bool {
        capabilities.contains("localStream")
            || capabilities.contains(
                "localStreamPlayback")
    }
    var hasOffHostPlayback: Bool {
        hasExternalPlayback || hasWebPlayback
            || hasLocalStreamPlayback
    }
    /// 单账号源（193）：一个源一个平台账号，
    /// 槽位 id=platform=源 id。我的页一行、
    /// 会话同步/历史/VIP 全走单槽路径，
    /// 与 multi 共用槽位逻辑不复制一套
    /// 源预期时长/主流选择/试看段标记（1.0.3）：
    /// expectedDurationSec/streamInfo 宿主已消费
    /// （截流主流判定），登记防未知能力刷屏
    var hasExpectedDuration: Bool {
        capabilities.contains("expectedDuration")
            || capabilities.contains("mainStreamSelection")
            || capabilities.contains("trialSegmentMarking")
    }
    /// 多线路聚合（源 playbackLines）：宿主按
    /// priority 串行试线，playable=false 不试
    var hasPlaybackLines: Bool {
        capabilities.contains("playbackLines")
            || capabilities.contains("multiLineAggregation")
            || capabilities.contains("lineAggregation")
            // 三源 1.0.3 实际声明名（202 日记
            // #508 未知能力）：与 playbackLines
            // 同义，登记后线路表门控才认
            || capabilities.contains("multiLinePlayback")
    }
    var hasSingleAccount: Bool {
        capabilities.contains("singleAccount")
            || declaredSingleAccount
    }
    var hasMultiAccount: Bool {
        !hasSingleAccount
            && (capabilities.contains("multiAccount")
                || accountSlots.count > 1)
    }
    /// 有账号槽位（multi 或 single）：我的页
    /// 槽位区/槽位状态赋值共用此门控
    var hasAccountSlots: Bool {
        hasMultiAccount || hasSingleAccount
    }
    var singleAccountSlot: ModuleAccountSlot? {
        hasSingleAccount ? accountSlots.first : nil
    }
    /// 账号槽位登记（181 平台区分）：历史/收藏
    /// 条目只有 source+sourceId 时，平台只能从
    /// 该源 manifest 声明的槽位 id 认，宿主不再
    /// 硬编码平台名前缀（写死三家=平台专属
    /// 逻辑，且新源槽位认不出）。parse 时登记，
    /// 条目归一化按模块 id 查
    private static let slotRegistryLock = NSLock()
    private static var slotIdsByModule:
        [String: [String]] = [:]
    static func accountSlotIds(
        moduleId: String
    ) -> [String] {
        slotRegistryLock.lock()
        defer { slotRegistryLock.unlock() }
        return slotIdsByModule[moduleId] ?? []
    }
    /// 旧多账号记录归属映射（193）：条目
    /// source=旧多账号源、platform=某平台，
    /// 且该平台的单账号源已装（注册表里
    /// moduleId==platform 且槽位含 platform）
    /// 时，归属映射到单账号源——只映射不删
    /// 数据；单源没装时原样归旧源。去重键
    /// 用映射后的 canonical id，旧多账号源 与
    /// 三源共存时同一条不重复显示
    static func canonicalModuleId(
        source: String, platform: String
    ) -> String {
        guard !platform.isEmpty, source != platform
        else { return source }
        slotRegistryLock.lock()
        defer { slotRegistryLock.unlock() }
        return (slotIdsByModule[platform] ?? [])
            .contains(platform) ? platform : source
    }
    /// 复合键归一（193）：dramaId=
    /// "旧源:platform:raw" 且 platform 单源
    /// 已装时映射为 "platform:platform:raw"，
    /// 与新源同步条目同键去重；墓碑/收藏
    /// 共用此口径。单源没装
    /// 或形状不符原样返回，只映射不删数据
    static func canonicalDramaId(_ dramaId: String) -> String {
        let parts = dramaId.split(
            separator: ":", maxSplits: 2,
            omittingEmptySubsequences: false)
        guard parts.count == 3 else { return dramaId }
        let source = String(parts[0])
        let platform = String(parts[1])
        let canonical = canonicalModuleId(
            source: source, platform: platform)
        guard canonical != source else { return dramaId }
        return canonical + ":" + platform
            + ":" + String(parts[2])
    }
    /// 注册表以启用中模块为准（193）：停用/
    /// 卸载的单源不触发旧记录归一映射，
    /// 历史仍归旧源可见可续播。ModuleStore
    /// reload 后整表刷新，parse 时的登记
    /// 只作商店未就绪时的兜底
    static func refreshSlotRegistry(
        _ entries: [(id: String, slots: [String])]
    ) {
        slotRegistryLock.lock()
        slotIdsByModule = Dictionary(
            entries.map { ($0.id, $0.slots) },
            uniquingKeysWith: { first, _ in first })
        slotRegistryLock.unlock()
    }
    private func registerAccountSlots() {
        guard !id.isEmpty else { return }
        Self.slotRegistryLock.lock()
        Self.slotIdsByModule[id] = accountSlots.map(\.id)
        Self.slotRegistryLock.unlock()
    }
    /// 会话同步契约（源 sessionSync 声明，旧多账号源
    /// 1.1.0 起）：export/import 动作名由源声明，
    /// 宿主只提供通用加密/同步/注入接口，不写源
    /// 专属逻辑。capabilities 含 sessionSync 或
    /// manifest.sessionSync 给了动作名即认
    var sessionSyncExportAction: String = ""
    var sessionSyncImportAction: String = ""
    var hasSessionSync: Bool {
        capabilities.contains("sessionSync")
            || !sessionSyncExportAction.isEmpty
    }

    var hasShortVideoMode: Bool {
        capabilities.contains("shortVideoMode")
            && !shortVideoSettingKey.isEmpty
    }

    /// 是否声明了历史同步命令
    var hasHistorySyncEntry: Bool { !historySyncEntry.isEmpty }

    /// 历史同步能力（用户定：只有绿果/抖音带账号
    /// 登录和历史同步，其他源不显示登录/同步按钮）：
    /// 只认 historySyncEntry 非空，或 capabilities
    /// 含 history/historySync。只声明 account/login
    /// 不算——抖音补声明 history 后才显示同步按钮，
    /// 无账号源（黄果/ai2048/taiav/西饭等）隐藏
    var hasHistoryCapability: Bool {
        hasHistorySyncEntry
            || capabilities.contains("history")
            || capabilities.contains("historySync")
    }

    /// 本次历史同步是否放行（181 合并核验门控）：
    /// 整源 history 能力放行；多账号逐平台只认
    /// manifest 声明的槽位 id——旧版任意非空
    /// accountId 都绕过门控，未知/未声明 history
    /// 的源也会被打 accountEntry("history")
    func canSyncHistory(accountId: String) -> Bool {
        if hasHistoryCapability { return true }
        guard hasAccountSlots, !accountId.isEmpty
        else { return false }
        return accountSlots.contains { $0.id == accountId }
    }

    /// 是否声明 host.pageFetch 页面内 fetch 桥：
    /// 只认 capabilities 含 pageFetch，未声明的
    /// 模块调用直接抛 page_fetch_unavailable
    var hasPageFetchCapability: Bool {
        capabilities.contains("pageFetch")
    }

    /// 模块是否有账号体系（退出登录/登录区门控的
    /// 单一口径，与安卓 hasAccountCapability 一致）：
    /// loginEntry/historySyncEntry 非空，或
    /// capabilities 含 history/login/account 任一。
    /// provider.supportsAccount 与「我的」页都读
    /// 这里，不再各写一份手写门控
    var supportsAccount: Bool {
        hasLoginEntry || hasHistorySyncEntry
            || capabilities.contains("history")
            || capabilities.contains("login")
            || capabilities.contains("account")
            || capabilities.contains("multiAccount")
            || capabilities.contains("singleAccount")
            || declaredSingleAccount
    }

    /// 宿主当前接口版本（接口2为接口1的超集，见
    /// docs/CONTRACT.md）：宿主同时支持1和2，旧模块
    /// api:1 继续兼容，api:2 模块走同一加载/分类/
    /// 详情/取流链，不设额外门控
    static let apiVersion = 2
    static let supportedApiVersions = [1, 2]
    static let knownCapabilities: Set<String> = [
        "search", "account", "suggestions", "recommendations", "danmaku",
        "devices", "rankings", "seasons", "cover", "metadata", "catalogState",
        "mediaAuth", "login", "historySync", "history",
        // lvguo 4.0.2 声明的扩展能力（模块仓库全适配
        // 补登记）：loginPage 宿主已消费（登录入口），
        // 其余为模块内部自适应/同步声明，登记后不再
        // 记未知能力日记
        "loginPage", "qualityCheck", "dailySync",
        "syncBidirectional", "officialQuality",
        // 抖音声明、宿主已消费：cookieExport（登录
        // cookie 全量导出）、sendCode（原生短信弹窗
        // 发码）；旧版未登记，每次解析清单都记一条
        // 未知能力日记刷屏
        "cookieExport", "sendCode",
        // warmup：进首页后台预热（抖音 1.0.8 身份+
        // 推荐首屏缓存），宿主已消费
        "warmup", "webFetch",
        // pageFetch：host.pageFetch 页面内同源 fetch
        // 桥（kind=search 专用，抖音 1.0.10 声明），
        // 宿主已消费，未就绪抛 page_fetch_unavailable
        // 供模块回落直连
        "pageFetch", "follow", "favorites",
        "shortVideo", "shortVideoMode",
        "externalPlayback", "multiAccount", "webPlayback", "webNativeHints",
        "borderlessPlayback", "qrLoginHints",
        "sessionSync", "sharedDeviceSlot",
        "noPrefetch",
        // comments：短视频评论（抖音 shortComments/
        // shortCommentPost），宿主已消费，登记后不再
        // 记未知能力日记
        "comments",
        // longLogin：长久登录源刷新资料后推会话
        // 续命（我的页已消费），登记后不再记
        // 未知能力日记
        "longLogin",
        // 多账号源 1.1.5/1.1.6 声明、宿主已消费：
        // librarySync/loginVerify（官方库对账/
        // 登录核验）、vipStatus/memberStatus
        // （先认 VIP）、fixedDeviceFingerprint
        // （固定指纹）、officialPlaybackInfo/
        // originalPagePlayback/memberPlayback
        // （官方原页本地播）、antiRisk（防风控
        // 口径声明）；登记后不再记未知能力日记
        "librarySync", "loginVerify",
        "vipStatus", "memberStatus",
        "fixedDeviceFingerprint",
        "officialPlaybackInfo", "originalPagePlayback",
        "memberPlayback", "antiRisk",
        // 多账号源 1.1.9 声明、189 宿主已消费：
        // embedPlayback（embed 主路线认 VIP）、
        // trialMarking（试看标记过滤）；登记后
        // 不再记未知能力日记（#484 实证刷屏）
        "embedPlayback", "trialMarking",
        // singleAccount：193 三源单账号声明，
        // 宿主已消费（单槽解析/我的页一行/
        // 会话同步），登记后不记未知日记
        "singleAccount",
        // 三源 1.0.3 声明、198 宿主已消费：
        // expectedDuration/mainStreamSelection/
        // trialSegmentMarking（预期时长佐证主流、
        // 试看段拒绝切原生）；playbackLines/
        // multiLineAggregation/lineAggregation
        // （多线路聚合串行试线）
        "expectedDuration", "mainStreamSelection",
        "trialSegmentMarking", "playbackLines",
        "multiLineAggregation", "lineAggregation",
        "multiLinePlayback",
        // 三源 1.0.5 声明（203 日记 #510 未知
        // 能力）：pictureContract 出画面契约、
        // fullSegmentGuard 全段守卫，宿主已按
        // 线路表/预期时长消费，登记防刷屏
        "pictureContract", "fullSegmentGuard",
        // 三源 1.0.7/1.0.8 声明、211 宿主对齐：
        // hostWebViewContract/vipFullSegmentRoute/
        // officialPageTopLevel（官方页 top-level
        // 全段路线，宿主已按线路表消费）
        "hostWebViewContract",
        "vipFullSegmentRoute",
        "officialPageTopLevel",
        // 三源 1.0.9 学红果本地播（211 宿主已
        // 接 accountEntry localStream）
        "localStream", "localStreamPlayback",
        "antiRiskQuota", "negativeCache",
        "reportPlaybackRisk", "vipSelfHealQuery",
        "cookieHarvestContract",
        // 加密封面（216 宿主已消费 manifest.
        // coverCrypto），登记防未知能力日记
        "coverCrypto",
    ]
    /// 未知能力日记去重：清单每次 reload/安装校验
    /// 都重新解析，同一模块同一组未知能力每次启动
    /// 只记一条，不刷屏（parse 可能并发，加锁）
    private static let unknownLogLock = NSLock()
    private static var loggedUnknownKeys: Set<String> = []
    /// Go moduleIDPattern：^[a-z0-9][a-z0-9_-]{0,31}$
    private static let idPattern = try! NSRegularExpression(
        pattern: "^[a-z0-9][a-z0-9_-]{0,31}$"
    )

    static func parse(_ data: Data) throws -> ModuleManifest {
        // 清单大小上限与安装侧 manifestLimit 同口径
        // （批次 D）：reload 直读磁盘文件时也不把超大
        // 文件整份读进 JSON 解析
        guard data.count <= 64 << 10 else {
            throw ModuleValidationError(message: "manifest.json 过大")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ModuleValidationError(message: "manifest.json 无法解析")
        }
        guard let dict = object as? [String: Any] else {
            throw ModuleValidationError(message: "manifest.json 无法解析")
        }
        return try parse(dict)
    }

    static func parse(_ dict: [String: Any]) throws -> ModuleManifest {
        var manifest = ModuleManifest()
        manifest.id = JSON.dictString(dict["id"])
        manifest.name = JSON.dictString(dict["name"])
        manifest.version = JSON.dictString(dict["version"])
        manifest.runtime = JSON.dictString(dict["runtime"])
        manifest.api = JSON.dictInt(dict["api"])
        // 数组条数上限（批次 D 缓存/解析上限）：清单
        // 本身已限 64KB，这里再防单字段塞满条目拖慢
        // allowsHost 逐条匹配
        manifest.hosts = Array(
            JSON.dictStringArray(dict["hosts"]).prefix(256)
        )
        manifest.insecureHosts = Array(
            JSON.dictStringArray(dict["insecureHosts"]).prefix(16)
        )
        manifest.capabilities = Array(
            JSON.dictStringArray(dict["capabilities"]).prefix(64)
        )
        if let adult = dict["adult"] as? Bool {
            manifest.adult = adult
        }
        // 与 adult 同口径取布尔声明，缺失保持 nil
        if let continuous = dict["continuousFeed"] as? Bool {
            manifest.continuousFeed = continuous
        }
        manifest.noPrefetch = JSON.dictBool(dict["noPrefetch"])
            || manifest.capabilities.contains("noPrefetch")
        manifest.mediaAuthPaths = Array(
            JSON.dictStringArray(dict["mediaAuthPaths"]).prefix(256)
        )
        manifest.rankings = ModuleRanking.parseList(dict["rankings"])
        manifest.loginEntry = JSON.dictString(dict["loginEntry"])
        if manifest.loginEntry.isEmpty,
           let accountDecl = dict["account"]
               as? [String: Any] {
            // 单账号 account.loginEntry 兜底
            manifest.loginEntry = JSON.dictString(
                accountDecl["loginEntry"])
        }
        manifest.historySyncEntry = JSON.dictString(dict["historySyncEntry"])
        if let mode = dict["shortVideoMode"] as? [String: Any] {
            manifest.shortVideoSettingKey =
                JSON.dictString(mode["settingKey"])
            manifest.shortVideoDefault =
                JSON.dictBool(mode["default"])
            manifest.shortVideoHomeFeed =
                JSON.dictString(mode["homeFeed"])
            manifest.shortVideoActions = Array(
                JSON.dictStringArray(mode["actions"]).prefix(16)
            )
        }
        manifest.settingItems =
            ModuleSettingItem.parseList(dict["settings"])
        if let ext = dict["externalPlayback"] as? [String: Any] {
            manifest.externalPlaybackEntry =
                JSON.dictString(ext["entry"])
        }
        if let web = dict["webPlayback"] as? [String: Any] {
            manifest.webPlaybackEntry =
                JSON.dictString(web["entry"])
        }
        if let sync = dict["sessionSync"] as? [String: Any] {
            manifest.sessionSyncExportAction =
                JSON.dictString(sync["exportAction"])
            manifest.sessionSyncImportAction =
                JSON.dictString(sync["importAction"])
        }
        if manifest.sessionSyncExportAction.isEmpty,
           manifest.capabilities.contains("sessionSync") {
            manifest.sessionSyncExportAction = "exportSession"
            manifest.sessionSyncImportAction = "importSession"
        }
        // 账号槽位解析（193 单账号适配）：多账号
        // 认 multiAccount.accounts；单账号认
        // account{slotCount:1,accountId=platform=id}
        // 与 multiAccount{enabled:false,slots:[单槽]}
        // （enabled:false 绝不判 multi，slots 只作
        // 兼容读取）。account 声明优先（cookie
        // Domains 以 account 为准），其次 slots
        let multi = dict["multiAccount"] as? [String: Any]
        let multiDisabled = (multi?["enabled"] as? Bool) == false
        let accountDecl = dict["account"] as? [String: Any]
        let accountSlotCount = JSON.dictInt(
            accountDecl?["slotCount"])
        var single = manifest.capabilities
            .contains("singleAccount") || multiDisabled
        if let accountDecl,
           (accountDecl["enabled"] as? Bool) != false,
           accountSlotCount == 1 || single {
            single = true
        }
        manifest.declaredSingleAccount = single
        let slotSource: Any?
        if single, let accountDecl,
           (accountDecl["enabled"] as? Bool) != false {
            slotSource = [accountDecl]
        } else if single, multiDisabled {
            slotSource = multi?["slots"]
                ?? multi?["accounts"] ?? dict["accounts"]
        } else {
            slotSource = multi?["accounts"] ?? dict["accounts"]
        }
        var parsedSlots = ModuleAccountSlot.parseList(
            slotSource)
        if single {
            // 单账号只留一槽；声明缺槽时按契约
            // accountId=platform=id 合成占位槽，
            // 槽位注册/会话同步/cookie 域不断链
            parsedSlots = Array(parsedSlots.prefix(1))
            if parsedSlots.isEmpty, !manifest.id.isEmpty {
                var slot = ModuleAccountSlot()
                slot.id = manifest.id
                slot.name = manifest.name.isEmpty
                    ? manifest.id : manifest.name
                parsedSlots = [slot]
            }
        }
        manifest.accountSlots = parsedSlots.map {
            var slot = $0
            slot.known = false
            slot.loggedIn = false
            // 清单占位槽不冒充已认会员：档位只认
            // status 实回，清单声明不算真信号
            slot.vip = false
            slot.vipLabel = ""
            slot.vipTier = "unknown"
            slot.vipKnown = false
            slot.vipExpiresAt = 0
            return slot
        }
        manifest.coverCrypto =
            CoverCryptoProtocol.parse(dict["coverCrypto"])
        if let proto = manifest.coverCrypto {
            CoverCryptoRegistry.register(proto)
        }
        manifest.registerAccountSlots()
        try manifest.validate()
        let unknown = manifest.capabilities.filter {
            !Self.knownCapabilities.contains($0)
        }
        if !unknown.isEmpty {
            let key = manifest.id + "|"
                + unknown.sorted().joined(separator: ",")
            unknownLogLock.lock()
            let firstTime = loggedUnknownKeys.insert(key).inserted
            unknownLogLock.unlock()
            if firstTime {
                DiaryStore.shared.add(
                    "模块 \(manifest.id) 声明了宿主未知的能力 "
                        + "[\(unknown.joined(separator: ", "))]"
                        + "，已忽略（不影响安装与使用）"
                )
            }
        }
        return manifest
    }

    /// 与 Go parseModule 的校验一一对应（错误文案沿用 Go 侧中文）
    func validate() throws {
        let range = NSRange(id.startIndex..., in: id)
        guard Self.idPattern.firstMatch(in: id, range: range) != nil else {
            throw ModuleValidationError(
                message: "模块标识只能用小写字母、数字、下划线和连字符，最长 32 个字符"
            )
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ModuleValidationError(message: "模块缺少名称")
        }
        guard runtime == "js" else {
            throw ModuleValidationError(message: "不支持的模块运行时 \(runtime)")
        }
        guard api > 0 else {
            throw ModuleValidationError(
                message: "模块缺少接口版本声明（manifest.api），当前应用支持接口版本1和2"
            )
        }
        guard Self.supportedApiVersions.contains(api) else {
            throw ModuleValidationError(
                message: "模块接口版本为 \(api)，当前应用支持1和2，请更新应用"
            )
        }
        guard adult != nil else {
            throw ModuleValidationError(message: "模块缺少 adult 声明")
        }
        // 未知能力不再拦安装（修复轮 36）：模块演进比
        // 宿主快，新能力（如登录、历史同步）先出现在模
        // 块清单里是常态——宿主不认识的能力忽略即可，
        // 认不全不该把整个模块拒之门外。未知名在解析
        // 后留一条日记便于对照（见 parse）
        let hasMediaAuth = capabilities.contains("mediaAuth")
        guard hasMediaAuth == !mediaAuthPaths.isEmpty else {
            throw ModuleValidationError(message: "媒体鉴权能力与 mediaAuthPaths 须同时声明")
        }
        for path in mediaAuthPaths {
            guard path.hasPrefix("/") else {
                throw ModuleValidationError(message: "mediaAuthPaths 的每一项须以 / 开头")
            }
        }
    }

    /// 与 Go allowsHost 对应：精确匹配或 `*.` 通配后缀
    func allowsHost(_ host: String) -> Bool {
        let host = host.lowercased()
        for rawPattern in hosts {
            let pattern = rawPattern
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if pattern.hasPrefix("*.") {
                let suffix = String(pattern.dropFirst(1)) // 保留前导点
                if host.hasSuffix(suffix) {
                    return true
                }
            } else if !pattern.isEmpty, pattern == host {
                return true
            }
        }
        return false
    }
}

/// 清单声明的一个榜单板：字段与四模块 manifest.rankings
/// 实测一致 {id, name, description}，title 容忍别名
/// 字段 title；缺 id 的条目丢弃，缺名回落 id
struct ModuleRanking: Identifiable, Equatable {
    var id: String = ""
    var title: String = ""

    static func parseList(_ value: Any?) -> [ModuleRanking] {
        // 条数上限同 categories 口径，防超大数组；
        // 同 id 只留第一条（与模块仓库 Catalog 解析
        // 同口径，重复 id 进榜单切换会身份错乱）
        var seen = Set<String>()
        return (value as? [Any] ?? []).prefix(64).compactMap { item in
            guard let dict = item as? [String: Any] else { return nil }
            let id = JSON.dictString(dict["id"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else {
                return nil
            }
            var ranking = ModuleRanking()
            ranking.id = id
            let name = JSON.dictString(dict["name"])
            let title = JSON.dictString(dict["title"])
            ranking.title = !name.isEmpty ? name
                : (!title.isEmpty ? title : id)
            return ranking
        }
    }
}

struct ModuleValidationError: Error, CustomStringConvertible, LocalizedError {
    var message: String
    var description: String { message }
    var errorDescription: String? { message }
}

/// manifest.settings 的一项源设置：目前只渲染
/// type=switch（抖音 1.0.13 短视频模式开关），
/// 其余类型解析保留但不呈现，防宿主合成未知控件
struct ModuleSettingItem: Identifiable, Equatable {
    var key: String = ""
    var type: String = ""
    var label: String = ""
    var detail: String = ""
    var defaultBool: Bool = false
    var id: String { key }

    static func parseList(_ value: Any?) -> [ModuleSettingItem] {
        var seen = Set<String>()
        return (value as? [Any] ?? []).prefix(16).compactMap { entry in
            guard let dict = entry as? [String: Any] else { return nil }
            let key = JSON.dictString(dict["key"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, seen.insert(key).inserted else {
                return nil
            }
            var item = ModuleSettingItem()
            item.key = key
            item.type = JSON.dictString(dict["type"])
            let label = JSON.dictString(dict["label"])
            item.label = label.isEmpty ? key : label
            item.detail = JSON.dictString(dict["description"])
            item.defaultBool = JSON.dictBool(dict["default"])
            return item
        }
    }
}

/// 多账号槽位（多账号源：官方源/官方源/官方源各一个）：
/// id 是回传源的 accountId/platform，name 只展示
struct ModuleAccountSlot: Identifiable, Equatable {
    var id: String = ""
    var name: String = ""
    var loggedIn: Bool = false
    var accountName: String = ""
    /// 平台账号头像（status.accounts avatar）：
    /// 每平台行显示头像+昵称，源给才显示
    var avatarURL: URL?
    /// 会话失效被动标记（多账号源 1.0.2）：源 status
    /// 只读本地会话、不探活，cookie 在但已失效时
    /// loggedIn=false 并带这三字段；宿主据此显示
    /// 「登录已失效/重新登录」，不误报未登录、也
    /// 不为校验登录态额外打官方接口
    var sessionExpired: Bool = false
    var sessionStale: Bool = false
    var needsRelogin: Bool = false
    var sessionHint: String = ""
    /// 本平台 cookie 域名（status.accounts /
    /// manifest multiAccount.accounts 给）：槽位
    /// 退出时只删本平台 WK cookie，拿不到绝不借
    /// login() 探路、也不报完全成功
    var cookieDomains: [String] = []
    /// status 是否明确给过该槽（180）：manifest
    /// 占位/快照回填为 false，未确认不出登录按钮
    var known: Bool = false
    /// VIP/会员认到（185 先认VIP，1.1.6 口径）：
    /// 源 status 给 vip/member 对象（或平铺
    /// isVip/vipTier/vipLabel）认到档位才为真，
    /// 宿主不猜；vipLabel 是源给的档位文案
    /// （SVIP/白金会员、黄金会员、VIP会员），
    /// 非会员/已过期/未知时为空不展示
    var vip: Bool = false
    var vipLabel: String = ""
    /// 档位 svip/gold/vip/none/unknown；
    /// vipKnown=false 即源回 unknown（无真
    /// 信号），绝不冒充会员或非会员
    var vipTier: String = "unknown"
    var vipKnown: Bool = false
    /// 会员到期毫秒（0=源没给）
    var vipExpiresAt: Int64 = 0

    static func parseList(_ value: Any?) -> [ModuleAccountSlot] {
        var seen = Set<String>()
        return (value as? [Any] ?? []).prefix(16).compactMap { entry in
            if let text = entry as? String {
                let id = text.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                guard !id.isEmpty, seen.insert(id).inserted
                else { return nil }
                return ModuleAccountSlot(id: id, name: id)
            }
            guard let dict = entry as? [String: Any] else {
                return nil
            }
            // 多账号源 status.accounts 形状 {id, name,
            // loggedIn, nickname}（另双写 accountId/
            // platform/accountName）：逐键取第一个非空，
            // 空串/null 不能遮蔽后面的真值（旧版 ?? 链
            // 遇 accountName:"" 就丢 nickname）。对齐
            // 安卓 ModuleAccountSlot.parseList
            func firstText(_ keys: [String]) -> String {
                for key in keys {
                    let text = JSON.dictString(dict[key])
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines)
                    if !text.isEmpty { return text }
                }
                return ""
            }
            var slot = ModuleAccountSlot()
            slot.id = firstText(
                ["accountId", "platform", "id", "key"])
            slot.name = firstText(
                ["name", "label", "platformName"])
            if slot.name.isEmpty { slot.name = slot.id }
            slot.loggedIn = JSON.dictBool(dict["loggedIn"])
                || JSON.dictBool(dict["isLoggedIn"])
            slot.accountName = firstText(
                ["accountName", "nickname", "userName",
                 "displayName", "nickName", "user_name"])
            let avatarText = firstText(
                ["avatar", "avatarUrl", "avatar_url",
                 "headImg", "headimgurl", "headUrl",
                 "avatar_uri"])
            if let url = URL(string: avatarText),
               url.scheme == "https" || url.scheme == "http" {
                slot.avatarURL = url
            }
            slot.sessionExpired = JSON.dictBool(
                dict["sessionExpired"])
            slot.sessionStale = JSON.dictBool(
                dict["sessionStale"])
            slot.needsRelogin = JSON.dictBool(
                dict["needsRelogin"])
                || slot.sessionExpired || slot.sessionStale
            slot.sessionHint = firstText(["sessionHint"])
            // 会员档位统一口径（MemberVipInfo）：
            // vip/member 对象优先、平铺
            // isVip/isMember/vipStatus/vipTier/
            // vipLabel 补空。旧版 vipLabel 非空即
            // 判会员，1.1.6 unknown 回「会员档位
            // 未知」会被误报 VIP——unknown/非会员/
            // 已过期一律 vip=false、文案清空
            if let info = MemberVipInfo.parse(
                container: dict) {
                slot.vip = info.isVip
                slot.vipLabel = info.isVip ? info.label : ""
                slot.vipTier = info.tier
                slot.vipKnown = info.known
                slot.vipExpiresAt = info.expiresAt
            }
            slot.cookieDomains = JSON.dictStringArray(
                dict["cookieDomains"])
                .map {
                    $0.trimmingCharacters(
                        in: .whitespacesAndNewlines)
                        .lowercased()
                        .trimmingCharacters(
                            in: CharacterSet(
                                charactersIn: "."))
                }
                .filter { !$0.isEmpty }
            // 失效会话绝不算已登录（源已如此回，宿主
            // 再守一道，防旧源/别名形状误报）
            if slot.sessionExpired || slot.sessionStale {
                slot.loggedIn = false
                slot.vip = false
                slot.vipLabel = ""
                slot.vipTier = "unknown"
                slot.vipKnown = false
                slot.vipExpiresAt = 0
            }
            slot.known = true
            guard !slot.id.isEmpty,
                  seen.insert(slot.id).inserted else { return nil }
            return slot
        }
    }
}
