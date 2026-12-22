import Foundation

/// 内嵌网页播放呈现目标（爱优腾 webPlayback）：
/// 官方播放页地址 + 标题/平台 + 官方 App 深链
/// （兜底按钮用，默认不跳）
struct WebPlaybackTarget: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let platform: String
    let moduleId: String
    var appURL: URL? = nil
    /// 多账号平台 id + cookie 域名 + 需重登标记
    /// （爱优腾 1.0.2）：需重登时页内提示，关页把
    /// 页内新登录会话 pullSession 回传源，状态才
    /// 能从失效变已登录，不反复提示
    var accountId: String = ""
    var cookieDomains: [String] = []
    var needsRelogin: Bool = false
    var userAgent: String = ""
    /// 原生化提示（爱优腾 1.0.3 nativeHints）：
    /// 有则注入藏边框/最高清/全屏脚本，无则旧行为
    var nativeHints: WebNativeHints? = nil
    /// 无边框路线（1.0.4）：url 是主路线（embed/
    /// lite/page），fallbackURL 是原官方播放页，
    /// 主路线加载失败/被拦回退打开它（只回退
    /// 一次，不循环）；borderless 时不藏元素、
    /// 不关弹窗、不重排播放器，只自动播放/
    /// 最高清/全屏
    var fallbackURL: URL? = nil
    var route: String = ""
    var borderless: Bool = false
    /// 多线路聚合表（198）：源 playbackLines，
    /// 主线失败/无画面/试看小段按 priority 串行
    /// 切下一可播线；playable=false 永不试。
    /// 无表时只有主线+原页回退旧行为不变
    var lines: [WebPlaybackLine] = []
    /// 源主流最短时长（minMainDurationSec）：
    /// 截流候选低于它不切原生（预期 85% 口径）
    var minMainDuration: Double = 0
    /// 截流切原生时的历史续播点（秒）：网页正片
    /// 进度优先，无则用它（调用方按同集未看完
    /// 历史填，规则与原生点播续播一致）
    var historyStart: Double = 0
    /// 本集预期时长（秒，181）：计划 durationMs/
    /// 同集历史时长/剧目时长文案，调用方填。截流
    /// 验流除 >100 秒外还要与它吻合，防把别的
    /// 长视频（预告合集/下一集预加载）认成正片；
    /// 0 = 未知，只走 >100 秒 + 网页时长双判
    var expectedDuration: Double = 0
    /// 网页播放进度回写（181）：截不到/不截流时
    /// 网页里看的进度也要进历史，否则关页续播
    /// 还停在进页那一刻。参数 (位置秒, 总时长秒)，
    /// 宿主节流后回调，调用方落历史
    var onWebProgress: ((Double, Double) -> Void)? = nil
    /// 截流验过主流的回调（179）：调用方据此把
    /// 网页播放换成原生 PlayerPage（带真会话写
    /// 历史进度）；未注入则不装截流 hook，维持
    /// 纯网页播放
    var onCaptured: ((PlaybackRequest) -> Void)? = nil
    /// 源下发 localStream 契约（211）：本地播
    /// 只认源取流出口，网页兜底时禁止宿主自行
    /// 截流猜流切原生（源契约 intercept=false）
    var suppressCapture: Bool = false
    /// 236 官方试看集（源 webTrialOnly，腾讯
    /// SVIP/付费 DRM 集）：试看就是官方给的
    /// 全部权益，试看开播不算卡死——不调度
    /// 30 秒试看久等切线/唤顶栏，不误切误拦；
    /// 页内报 70013069 且无画面时无画面超时
    /// 收紧到 12 秒，早切官方试看备线不干等
    /// 30 秒（日记 585 第 10 集）。不绕 DRM、
    /// 不补签名，权益仍由官方页决定
    var webTrialOnly: Bool = false
    /// 集表与切集（223）：调用方（详情/历史的
    /// makeWebTarget）把集表标签、当前集号和
    /// 「按集号取新 target」的回调一起装进来，
    /// 网页层选集/上下集/自动连播共用这一口子。
    /// 切集就是换 target 重载，cookie 库按
    /// moduleId 共用不变，每集一次取址请求，
    /// 不预取邻集（external 源预取等于提前发
    /// 取流请求，防风控同原生 captured 会话）。
    /// 没装集表的入口（如单集/无集表源）标签为空，
    /// 网页层不出选集钮、不连播，如实降级
    var episodeLabels: [String] = []
    var episodeIndex: Int = -1
    var resolveEpisode:
        (@MainActor (Int) async
            -> WebEpisodeResolution)? = nil

    var hasEpisodeTable: Bool {
        resolveEpisode != nil
            && episodeLabels.count > 1
            && episodeLabels.indices
                .contains(episodeIndex)
    }
    /// inline + 宿主自绘控件的平台集合（204 优酷
    /// 定版，222 腾讯照走）：这层只管 allowsInline/
    /// hints.fullscreen/全屏与 PiP 封堵/模板自动全屏。
    /// 优酷三处分段专属（试看过滤、关页补报、分段
    /// 进度累计）不在这层，腾讯整集时长不跟着扩；
    /// 爱奇艺不在集合里，它能播的形态一项不动
    static let inlineHostControlPlatforms:
        Set<String> = ["youku", "tencent"]

    var usesInlineHostControls: Bool {
        Self.inlineHostControlPlatforms
            .contains(accountId)
    }

    /// 截流开关：只爱优腾三平台、非需重登（页内
    /// 登录中途不许被切走）、调用方已接回调才装
    var captureEnabled: Bool {
        // 204 调研结论：优酷网页流本就是分段下发，
        // 整集 master 清单不一定在网页里出现，死等
        // 截流切原生只会截到几分钟短段。优酷定版
        // 留网页播全段+宿主自绘控件（203 底栏），
        // 不再装截流；腾讯/爱奇艺 top-level 官方页
        // 截流照常，验过整集主流才切原生
        ["tencent", "iqiyi"].contains(accountId)
            && !needsRelogin
            && !suppressCapture
            && onCaptured != nil
    }

    /// 生效 UA：deviceFingerprint UA 优先（固定
    /// 身份三端共用一个网页终端位，字段经
    /// effectiveHints 可达且已过平台门控，串平台
    /// hints 整段不认自然不取）；无指纹用源显式
    /// UA（解析侧已用指纹 UA 补空），再无回默认
    var effectiveUserAgent: String {
        let hints = effectiveHints
        let fingerprintUA = hints?.deviceFingerprint?
            .userAgent ?? hints?
            .sessionWarmDeviceFingerprint?.userAgent ?? ""
        let declared = !fingerprintUA.isEmpty
            ? fingerprintUA
            : (userAgent.isEmpty
                ? ModuleHostBridge.defaultUserAgent
                : userAgent)
        // 爱奇艺形态分线（日记 #558）：196 为修
        // 半屏空白把 lite 和 page 一律纠偏成移动
        // UA，www 原页带桌面 UA 从没真加载过，恒
        // 落 m 站，m 站对免费集也只给 6 分钟试看。
        // 现在只纠偏 lite/m（m 页吃桌面 UA 按桌面
        // 宽排版、再被 fill fixed 顶偏半屏，那件
        // 还在）；www 的 page 线放行源声明桌面 UA，
        // 视口由播放层按线路声明注 1280（见
        // iqiyiDesktopViewportWidth）。196 半屏的
        // 另一半成因——源 fillCss 写死桌面 embed
        // 偏移——模板早已对爱奇艺非 embed 跳过、
        // 只走通用铺满，这次不再叠着。embed 桌面
        // 契约不动；会话 cookie 同库，不因 UA
        // 切换丢登录
        let routeText = route.isEmpty
            ? (hints?.route ?? "") : route
        if accountId == "iqiyi" {
            if Self.isIqiyiMobileLine(
                route: routeText, url: url) {
                return Self.isDesktopUserAgent(declared)
                    ? ModuleHostBridge.defaultUserAgent
                    : declared
            }
            if Self.isIqiyiDesktopPageLine(
                route: routeText, url: url),
               !Self.isDesktopUserAgent(declared) {
                // 首载归一自 lite 时顶层 UA 可能还
                // 是 lite 的移动串、指纹又没到场：
                // 按源 uaPrecedence=line.userAgent
                // 捞 page 线声明的桌面 UA，不硬编
                // 宿主自己的，免得跟登录指纹分叉；
                // 源一处桌面 UA 都没给才照旧用
                // declared，日记形态行会如实报移动
                let desktop = iqiyiDeclaredDesktopUserAgent
                if !desktop.isEmpty { return desktop }
            }
        }
        return declared
    }

    /// UA 形态（只分桌面/移动，不解析版本）：
    /// 桌面认 Windows NT/Macintosh（iPhone 串里
    /// 是 like Mac OS X，不含 Macintosh，不误判）
    static func isDesktopUserAgent(
        _ userAgent: String
    ) -> Bool {
        userAgent.contains("Windows NT")
            || userAgent.contains("Macintosh")
    }

    static func userAgentShape(
        _ userAgent: String
    ) -> String {
        if isDesktopUserAgent(userAgent) { return "桌面" }
        if userAgent.contains("iPhone")
            || userAgent.contains("iPad")
            || userAgent.contains("Android")
            || userAgent.contains("Mobile") {
            return "移动"
        }
        return "未知"
    }

    /// 爱奇艺移动线：lite 路线或 m 站主机，任一
    /// 命中就是移动形态（page 路线名顶在 m 站
    /// 地址上也算移动，主机为准不认标签）
    static func isIqiyiMobileLine(
        route: String, url: URL
    ) -> Bool {
        route == "lite"
            || url.host?.lowercased() == "m.iqiyi.com"
    }

    /// 爱奇艺 www 桌面线：主机是 www（或裸域）且
    /// 路线是 page/未声明。embed 不进这条——它
    /// 自己的桌面契约照旧，宿主不替它注视口；
    /// passport/vip 等子域也不进，登录/付费页
    /// 不是播放桌面线
    static func isIqiyiDesktopPageLine(
        route: String, url: URL
    ) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return (host == "www.iqiyi.com"
            || host == "iqiyi.com")
            && (route == "page" || route.isEmpty)
    }

    /// 源声明过的桌面 UA（爱奇艺 www 线捞 UA
    /// 用）：指纹优先（固定身份，跟登录同一
    /// 串），其次 www page 线自带，再其次顶层
    /// 显式 UA；一处桌面串都没有回空，宿主不
    /// 硬编自己的桌面 UA 占第二个终端形态
    var iqiyiDeclaredDesktopUserAgent: String {
        let hints = effectiveHints
        let candidates: [String] = [
            hints?.deviceFingerprint?.userAgent ?? "",
            hints?.sessionWarmDeviceFingerprint?
                .userAgent ?? "",
        ] + lines.filter {
            Self.isIqiyiDesktopPageLine(
                route: $0.route, url: $0.url)
        }.map(\.userAgent) + [userAgent]
        return candidates.first {
            Self.isDesktopUserAgent($0)
        } ?? ""
    }

    /// 爱奇艺 www 桌面线视口宽：www page 线声明
    /// 的 viewportWidth 优先（源恒 1280），其次
    /// 指纹视口；都缺或给的是移动宽（<800）才
    /// 落 1280——桌面 UA 配设备宽窄视口，官方
    /// 多半按窄屏排版，等于桌面线只放行一半
    var iqiyiDesktopViewportWidth: Int {
        let lineWidth = lines.first {
            Self.isIqiyiDesktopPageLine(
                route: $0.route, url: $0.url)
                && $0.viewportWidth >= 800
        }?.viewportWidth ?? 0
        if lineWidth >= 800 { return lineWidth }
        let hints = effectiveHints
        let fingerprintWidth = hints?
            .deviceFingerprint?.viewportWidth
            ?? hints?.sessionWarmDeviceFingerprint?
                .viewportWidth ?? 0
        return fingerprintWidth >= 800
            ? fingerprintWidth : 1280
    }

    /// 爱奇艺某条线该用的 UA（首载之外的切线/
    /// 回退原页/新窗共用这一口径，防三处各写
    /// 一份再漂移）：移动线只认移动串（线自带
    /// 移动串用自带，否则默认移动 UA），www
    /// page 线只认桌面串（线自带桌面串用自带，
    /// 否则捞源声明），其余（embed、passport
    /// 等子域）回 nil，调用方保持它原来的
    /// 逻辑不动
    func iqiyiUserAgent(
        route: String, url: URL,
        lineUserAgent: String = ""
    ) -> String? {
        guard accountId == "iqiyi" else { return nil }
        if Self.isIqiyiMobileLine(route: route, url: url) {
            return !lineUserAgent.isEmpty
                && !Self.isDesktopUserAgent(lineUserAgent)
                ? lineUserAgent
                : ModuleHostBridge.defaultUserAgent
        }
        if Self.isIqiyiDesktopPageLine(
            route: route, url: url) {
            if Self.isDesktopUserAgent(lineUserAgent) {
                return lineUserAgent
            }
            let desktop = iqiyiDeclaredDesktopUserAgent
            return desktop.isEmpty ? nil : desktop
        }
        return nil
    }

    /// 生效 hints：平台与账号槽位对不上时整段不认
    /// （防串平台选择器），对得上/未声明平台才注入。
    /// 注入、顶栏自动隐藏、横屏请求共用这一口径
    /// external 计划 → 网页播放目标（详情/历史续播
    /// 共用同一门控：hints/无边框能力未声明不认，
    /// preload 只认清单域名，embed 不藏控件）
    static func make(
        provider: ModuleProvider, ext: ExternalPlayback,
        title: String
    ) -> WebPlaybackTarget? {
        guard let web = ext.webURL,
              let scheme = web.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else { return nil }
        // 189 认源直给 embed（源 1.1.9）：185 改道
        // 原官方页后腾讯 VIP 没认、只给 720P 试看；
        // embed 是官方播放器本体，加载前注入会话
        // （beginInitialLoad 等 SessionSync 恢复）
        // 即认 VIP 最高清，截流 hook 照常装在
        // embed 上验过主流切本地播放器。原页只作
        // embed 加载失败/被拦的回退，不再当主路线
        // 路线/回退认领（193）：borderless 能力
        // 源照旧；单账号 webPlayback 源（如爱
        // 奇艺 lite，无 borderless 声明）也认
        // embed/lite 路线与原页回退，确定失败
        // 才回退+冷却的 192 口径不变。borderless
        // 本身仍只认能力声明，不藏 lite 边框
        let routeAllowed =
            provider.manifest.hasBorderlessPlayback
            || (provider.manifest.hasSingleAccount
                && provider.manifest.hasWebPlayback)
        let borderlessRoute = routeAllowed
            ? ext.route : ""
        let borderless =
            provider.manifest.hasBorderlessPlayback
            && ext.borderless
        // 能力门控（199）：多线路双门——路线
        // 放行且源声明 playbackLines/
        // multiLineAggregation 才认线路表；
        // 预期时长只认 expectedDuration 等声明
        // （截流佐证与路线无关，不带路线门）。
        // 旧版只按 routeAllowed 放行，未声明
        // 能力的源给线路表/预期也照单全收
        let linesAllowed = routeAllowed
            && provider.manifest.hasPlaybackLines
        let gatedLines = linesAllowed ? ext.lines : []
        if !ext.lines.isEmpty, gatedLines.isEmpty {
            DiaryStore.shared.add(
                "多线路未放行：源能力/路线未声明"
                    + "，线路表忽略"
                    + " 平台=" + ext.accountId)
        }
        // 204 调研定版（GitHub/网上核过）：腾讯/
        // 爱奇艺 VIP 内容 embed 是分享外嵌壳，受限
        // 剧集恒 400/只给试看，且 iOS ITP 拦跨站
        // iframe 第三方 cookie，会话注入了服务端也
        // 收不到、判未登录。唯一正路是官方页
        // top-level 主框架直载（本视图 load 本就是
        // 主框架，问题在源把 embed/lite 排主线）。
        // 宿主在此归一：embed 线标不可播永不试，
        // 主线是 embed/lite 时换官方页（fallback
        // 或线路表 page 线）当首载，lite 留作切线
        // 备选；无线可换才保留原主线不裸奔黑屏
        let platformId = ext.accountId.isEmpty
            ? (provider.manifest
                .singleAccountSlot?.id ?? "")
            : ext.accountId
        var primaryURL = web
        var primaryRoute = borderlessRoute
        var primaryBorderless = borderless
        var primaryFallback = routeAllowed
            ? ext.fallbackURL : nil
        var normalizedLines = gatedLines
        let isTencentOrIqiyi: Bool =
            platformId == "tencent"
            || platformId == "iqiyi"
        if isTencentOrIqiyi {
            for index in normalizedLines.indices
            where normalizedLines[index].route
                == "embed" {
                normalizedLines[index].playable = false
            }
            // page 线优先、lite 次之、其余垫后，
            // 组内保持源 priority 顺序
            let pageLines = normalizedLines.filter {
                $0.route == "page"
            }
            let liteLines = normalizedLines.filter {
                $0.route == "lite"
            }
            let otherLines = normalizedLines.filter {
                $0.route != "page" && $0.route != "lite"
            }
            normalizedLines = pageLines + liteLines
                + otherLines
            let primaryIsEmbedOrLite: Bool =
                primaryRoute == "embed"
                || primaryRoute == "lite"
            if primaryIsEmbedOrLite {
                let pageLine = pageLines.first {
                    $0.playable
                }
                if let fallback = primaryFallback {
                    // lite 原主线留作切线备选：线路表
                    // 里没有就补一条，www 页无数据时
                    // 203 空 video 切线还能切回 m 页
                    if primaryRoute == "lite",
                       !normalizedLines.contains(
                           where: { $0.url == web }) {
                        normalizedLines.append(
                            WebPlaybackLine(
                                route: "lite", url: web,
                                priority: 90,
                                playable: true))
                    }
                    primaryURL = fallback
                    primaryRoute = "page"
                    primaryBorderless = false
                    primaryFallback = nil
                } else if let pageLine {
                    primaryURL = pageLine.url
                    primaryRoute = "page"
                    primaryBorderless = false
                }
                if primaryRoute == "page" {
                    DiaryStore.shared.add(
                        "top-level官方页首载 平台="
                            + platformId
                            + " 原路线=" + borderlessRoute
                            + " embed线已排除")
                } else {
                    // 无 fallback/无可播 page 线只能
                    // 保留原主线：记日记分清是源没给
                    // 官方页，不是归一没生效
                    DiaryStore.shared.add(
                        "top-level归一无官方页可换 平台="
                            + platformId
                            + " 保留路线=" + primaryRoute)
                }
            }
        }
        let extRouteEmbedOrLite: Bool =
            ext.route == "embed"
            || ext.route == "lite"
        if isTencentOrIqiyi, !routeAllowed,
           extRouteEmbedOrLite {
            DiaryStore.shared.add(
                "top-level归一被能力门控拦 平台="
                    + platformId
                    + " 源路线=" + ext.route)
        }
        let expectedAllowed =
            provider.manifest.hasExpectedDuration
        // 切线 hints（199）：主线无边框时旧版把
        // hide/close/hideChrome 清空，切到 page/
        // lite 线后藏边框无从做起。有可播非
        // embed 线时保留选择器，JS 按当前线
        // borderless 判定，embed 线仍不藏
        let hasNonEmbedLine: Bool =
            normalizedLines.contains {
                $0.playable && $0.route != "embed"
                    && !$0.route.isEmpty
            }
        let hasPlayableEmbedOrLiteLine: Bool =
            normalizedLines.contains {
                $0.playable
                    && ($0.route == "embed"
                        || $0.route == "lite")
            }
        // 最高清兜底标签（189）：源 hints 没给
        // qualityLabels 时 embed 内选档脚本直接
        // 收工、停在默认 720P；宿主补通用档位序
        // （锁定/试看/开通档 pickQuality 会跳过，
        // 普通 VIP 不会误点 SVIP 臻彩）
        let fallbackQualityLabels: [String] = [
            "臻彩", "蓝光", "4K", "2160P", "1440P",
            "1080P", "超清", "720P", "高清",
        ]
        var gatedHints: WebNativeHints?
        if provider.manifest.hasWebNativeHints,
           var hints = ext.nativeHints {
            // 204 首载已归一 page 时不许按旧 embed
            // borderless 清藏边框选择器，官方页边框
            // 要藏；只有真 embed 首载才清
            let clearHideSelectors: Bool =
                (primaryBorderless
                    || (hints.borderless
                        && primaryRoute == "embed"))
                && !hasNonEmbedLine
            if clearHideSelectors {
                hints.hideSelectors = []
                hints.hideChrome = false
                hints.closeSelectors = []
            }
            let needsQualityLabels: Bool =
                hints.qualityLabels.isEmpty
                && (primaryRoute == "page"
                    || borderlessRoute == "embed"
                    || borderlessRoute == "lite"
                    || hasPlayableEmbedOrLiteLine)
            if needsQualityLabels {
                hints.qualityLabels =
                    fallbackQualityLabels
            }
            hints.preloadUrls = hints.preloadUrls.filter {
                URL(string: $0)?.host.map {
                    provider.manifest.allowsHost($0)
                } ?? false
            }
            gatedHints = hints
        } else if routeAllowed
            && shouldSynthesizeHints(
                primaryRoute: primaryRoute,
                borderlessRoute: borderlessRoute,
                platformId: platformId,
                hasPlayableEmbedOrLiteLine:
                    hasPlayableEmbedOrLiteLine) {
            // 源给了 embed 路线却没给 hints：合成
            // 最小原生化（自动播放/最高清/全屏，
            // 不藏元素），embed 不裸奔默认档
            var hints = WebNativeHints()
            hints.platform = ext.accountId.isEmpty
                ? (provider.manifest
                    .singleAccountSlot?.id ?? "")
                : ext.accountId
            hints.route = primaryRoute
            hints.borderless = primaryBorderless
            hints.autoPlay = true
            hints.fullscreen = true
            hints.qualityLabels = fallbackQualityLabels
            gatedHints = hints
        }
        if isTencentOrIqiyi {
            gatedHints?.route = primaryRoute
            gatedHints?.borderless = primaryBorderless
        }
        // 207 init 内三元先落带标注变量
        let slotId: String = provider.manifest
            .singleAccountSlot?.id ?? ""
        let targetAccountId: String =
            ext.accountId.isEmpty ? slotId : ext.accountId
        let slotDomains: [String] = provider.manifest
            .singleAccountSlot?.cookieDomains ?? []
        let targetCookieDomains: [String] =
            ext.cookieDomains.isEmpty
            ? slotDomains : ext.cookieDomains
        let targetMinMain: Double = expectedAllowed
            ? ext.minMainDuration : 0
        var target = WebPlaybackTarget(
            url: primaryURL, title: title,
            platform: ext.platform,
            moduleId: provider.manifest.id,
            appURL: ext.appURL,
            // accountId/cookie 域兜底单槽声明
            // （193）：源没给时补本家，播放前
            // 注入会话认 VIP、关页 pullSession
            // 回传、清 cookie 只本家域不断链
            accountId: targetAccountId,
            cookieDomains: targetCookieDomains,
            needsRelogin: ext.needsRelogin,
            userAgent: ext.userAgent,
            nativeHints: gatedHints,
            fallbackURL: primaryFallback,
            route: primaryRoute,
            borderless: primaryBorderless,
            // 多线路/预期时长（199 能力门控）：
            // 未声明对应能力的源不认线路表/
            // 预期时长，调用方计划/历史时长兜底
            lines: normalizedLines,
            minMainDuration: targetMinMain)
        target.expectedDuration = expectedAllowed
            ? ext.expectedDuration : 0
        target.suppressCapture =
            ext.localStream?.enabled == true
            && ext.localStream?.webOnly != true
        // 202 预期时长留痕：优酷截流报无预期
        // 佐证时分不清源没给/能力门控拦/调用方
        // 覆盖，进页先记一笔（只记秒数不记地址）
        if ["tencent", "iqiyi", "youku"]
            .contains(target.accountId) {
            var diaryMsg: String =
                "网页播放预期时长 平台=" + target.accountId
            diaryMsg += " 源预期=\(Int(ext.expectedDuration))秒"
            diaryMsg += " 门控后=\(Int(target.expectedDuration))秒"
            diaryMsg += " 主流门槛=\(Int(target.minMainDuration))秒"
            diaryMsg += " 线路=\(target.lines.count)"
            DiaryStore.shared.add(diaryMsg)
        }
        return target
    }

    /// 合成 hints 判定（205 拆表达式防
    /// type-check 超时）：page 首载三平台/
    /// embed/lite 路线/有可播 embed/lite 线
    private static func shouldSynthesizeHints(
        primaryRoute: String,
        borderlessRoute: String,
        platformId: String,
        hasPlayableEmbedOrLiteLine: Bool
    ) -> Bool {
        let pagePlatform: Bool =
            primaryRoute == "page"
            && (platformId == "tencent"
                || platformId == "iqiyi"
                || platformId == "youku")
        let embedOrLiteRoute: Bool =
            borderlessRoute == "embed"
            || borderlessRoute == "lite"
        return pagePlatform || embedOrLiteRoute
            || hasPlayableEmbedOrLiteLine
    }

    var effectiveHints: WebNativeHints? {
        guard var hints = nativeHints else { return nil }
        // platform/accountId 任一非空就要求相等：
        // 一边声明平台一边没账号槽位（或反之）都
        // 是串平台风险，整段 hints 不认
        if (!hints.platform.isEmpty || !accountId.isEmpty),
           hints.platform != accountId {
            return nil
        }
        // sessionWarm 账号对不上只关 warm，不误
        // 伤其余 hints；warm 只注入已有 cookie
        if hints.sessionWarmEnabled,
           !hints.sessionWarmAccountId.isEmpty,
           hints.sessionWarmAccountId != accountId {
            hints.sessionWarmEnabled = false
        }
        // sessionWarm cookie 域名串平台过滤：声明
        // 里混了别家域名只留本平台的，全串则整段
        // 关 warm，注入不许把别家会话带进来
        if hints.sessionWarmEnabled {
            hints.sessionWarmCookieDomains =
                WebStreamCapture.scopedCookieDomains(
                    hints.sessionWarmCookieDomains,
                    accountId: accountId,
                    declaredOnly: true)
            if hints.sessionWarmCookieDomains.isEmpty {
                hints.sessionWarmEnabled = false
            }
        }
        if borderless || hints.borderless {
            // 有可播非 embed 线时保留藏边框选择器
            // （199 切线 hints 更新），JS 按当前
            // 线判定 borderless，embed 线不藏、
            // page/lite 线照常藏
            let hasNonEmbedLine = lines.contains {
                $0.playable && $0.route != "embed"
                    && !$0.route.isEmpty
            }
            if !hasNonEmbedLine {
                hints.hideSelectors = []
                hints.hideChrome = false
                hints.closeSelectors = []
            }
            hints.borderless = true
            if hints.route.isEmpty { hints.route = route }
        }
        // 204 优酷定版网页播+宿主自绘控件，222
        // 腾讯照走：关 hints 自动全屏，不进系统
        // 播放器抢走快进/拖进度/倍速底栏；横屏
        // 由宿主 wantsLandscape 请求，画面照样
        // 铺满。爱奇艺不在集合里，形态不动
        if usesInlineHostControls {
            hints.fullscreen = false
        }
        // 需重登（181）：登录入口/付费墙不能被
        // 铺满播放器盖住、边框不能藏、滚动不能
        // 锁——整段降级为只自动播放，页内能点能
        // 滚能登录；画质等重登后下次进页再原生化
        if needsRelogin {
            hints.hideSelectors = []
            hints.closeSelectors = []
            hints.fillCss = ""
            hints.hideChrome = false
            hints.lockScroll = false
            hints.fullscreen = false
            // injectScript 多为铺满/藏边框类，无法
            // 在宿主侧分类，需重登整段不执行，防
            // 盖住登录入口/付费墙（重登后下次进
            // 页再执行）
            hints.injectScript = ""
        }
        return hints
    }

    /// 时长文案 → 秒（181）：「45分钟」「1小时
    /// 20分」「2700秒」「1:23:45」「83:20」都认；
    /// 解析不出回 0（预期时长未知，不硬猜）
    static func parseDurationText(_ text: String) -> Double {
        let value = text.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return 0 }
        if value.contains(":") {
            let parts = value.split(separator: ":")
                .map { Double($0) }
            guard parts.count == 2 || parts.count == 3,
                  parts.allSatisfy({ $0 != nil })
            else { return 0 }
            let numbers = parts.compactMap { $0 }
            return numbers.count == 3
                ? numbers[0] * 3600 + numbers[1] * 60
                    + numbers[2]
                : numbers[0] * 60 + numbers[1]
        }
        func number(before unit: String) -> Double {
            guard let range = value.range(of: unit)
            else { return 0 }
            let head = value[..<range.lowerBound]
            let digits = head.reversed().prefix {
                $0.isNumber || $0 == "."
            }.reversed()
            return Double(String(digits)) ?? 0
        }
        let total = number(before: "小时") * 3600
            + number(before: "分钟") * 60
            + number(before: "分") * 60
            + number(before: "秒")
        // 「45分钟」会被分钟+分双计，命中分钟时
        // 分那项与分钟同值，扣掉一份
        let minuteDoubleCount = value.contains("分钟")
            ? number(before: "分") * 60 : 0
        return total - minuteDoubleCount
    }
}

/// 关页原因留痕盒（222）：视图侧（顶栏关闭/边缘
/// 手势）先写原因再 dismiss，协调器拆除时读它记
/// 一行日记；协调器自己知道的自动切原生也写这里。
/// 用引用类型是因为 dismiss 后 SwiftUI 未必再跑
/// updateUIView，@State 传不进协调器
final class WebPlaybackCloseTracker {
    var reason: String = ""
    func note(_ value: String) {
        // 先写者为准：顶栏关闭后拆除流程里再有
        // 自动动作也不改口
        if reason.isEmpty { reason = value }
    }
}

/// 切集取址结果（223）：失败带人话原因（锁集/
/// 源没回播放地址/取址错误原文），网页层原地
/// toast 不切走，旧集照常播，不静默吞
enum WebEpisodeResolution {
    case target(WebPlaybackTarget)
    case failed(String)
}

/// 页内播放回报（223）：协调器判完正片/试看/
/// 分段再报给视图，视图据此做续播跳转、ended
/// 自动连播和手势层状态，不在视图里再判一遍
/// 时长口径。pos/dur 与控件口径一致——优酷分段
/// 时是本段位置/时长，整集时是整集值；
/// isMainContent 是 noteWebProgress 的正片判定
/// （时长吻合预期、非试看嫌疑、非短广告），
/// trial 是页内试看标记原文，segmentMode 是
/// 优酷分段下发（分段 ended 是段尾不是集尾，
/// 分段里 seekFrac 也到不了整集位置，连播和
/// 续播跳转都得让开）
struct WebPlaybackReport {
    let event: String
    let pos: Double
    let dur: Double
    let isMainContent: Bool
    let trial: Bool
    let segmentMode: Bool
}
