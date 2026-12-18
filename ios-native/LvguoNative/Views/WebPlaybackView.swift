import AVFoundation
import SwiftUI
import UIKit
import WebKit
import CryptoKit
import Network

/// 模块网页数据存储（webPlayback 内嵌播放配套）：
/// 按模块 id 派生固定 UUID 的持久化
/// WKWebsiteDataStore，登录页与内嵌网页播放页共用
/// 同一个——登录一次 cookie 就留在该模块自己的库
/// 里，点集内嵌打开官方播放页即已登录状态、会员
/// 画质直接生效，不用跳官方 App、不用重复登录。
/// 各模块互相隔离（不同 UUID 不同库），退出登录
/// 时整库清空（ModuleLoginSessionBox.clearForLogout）
enum ModuleWebDataStore {
    /// 实例缓存（192）：同一模块恒用同一
    /// WKWebsiteDataStore 实例。旧版每次调用新建
    /// 实例，登录/注入/播放各拿各的，cookie 落盘
    /// 与回读跨实例不一致表现为「存不住」每轮
    /// 重注入；缓存后全链共用一个库对象
    private static var cache: [String: WKWebsiteDataStore] = [:]
    private static let cacheLock = NSLock()

    static func store(for moduleId: String) -> WKWebsiteDataStore {
        cacheLock.lock()
        if let hit = cache[moduleId] {
            cacheLock.unlock()
            hit.proxyConfigurations = ProxySettings
                .webProxyConfigurations(moduleId: moduleId)
            return hit
        }
        cacheLock.unlock()
        let digest = SHA256.hash(
            data: Data("lvguo-webstore-\(moduleId)".utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]))
        let store = WKWebsiteDataStore(
            forIdentifier: uuid)
        // WebView 代理（181 合并核验）：登录/网页
        // 播放共用本库，挂该模块生效的代理配置；
        // 无条件赋值清旧配置，manual 挂代理、
        // auto/direct 空数组跟系统（WKWebView 不吃 URLSession 代理）
        store.proxyConfigurations = ProxySettings
            .webProxyConfigurations(moduleId: moduleId)
        cacheLock.lock()
        cache[moduleId] = store
        cacheLock.unlock()
        return store
    }

    /// 退出登录整库清空（cookie/缓存/本地存储全清）。
    /// 只许单账号源/卸载用：爱优腾三平台共用一个
    /// 模块库，退一家走 clear(moduleId:cookieDomains:)
    /// 只清本平台，整库清会把另两家一起踢掉
    static func clear(moduleId: String) {
        let store = store(for: moduleId)
        store.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) {}
    }

    /// 按平台退出只清本平台（cookie 隔离）：只删
    /// 域名命中 cookieDomains（等于/子域）的
    /// cookie 与同域网站数据记录，另两家会话不动。
    /// cookieDomains 为空不猜、不整库清（宁可留
    /// 会话也不能误踢其他平台），调用方须传本
    /// 平台声明域名
    static func clear(
        moduleId: String, cookieDomains: [String]
    ) {
        let normalized = cookieDomains.map {
            $0.lowercased().trimmingCharacters(
                in: CharacterSet(charactersIn: "."))
        }.filter { !$0.isEmpty }
        guard !normalized.isEmpty else { return }
        func inScope(_ domain: String) -> Bool {
            let domain = domain.lowercased()
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: "."))
            return normalized.contains {
                domain == $0
                    || domain.hasSuffix("." + $0)
            }
        }
        let store = store(for: moduleId)
        Task { @MainActor in
            for cookie in await store.httpCookieStore
                .allCookies()
            where inScope(cookie.domain) {
                await store.httpCookieStore
                    .deleteCookie(cookie)
            }
            let records = await store.dataRecords(
                ofTypes: WKWebsiteDataStore
                    .allWebsiteDataTypes())
            let mine = records.filter {
                inScope($0.displayName)
            }
            if !mine.isEmpty {
                await store.removeData(
                    ofTypes: WKWebsiteDataStore
                        .allWebsiteDataTypes(),
                    for: mine)
            }
        }
    }
}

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
        // 爱奇艺 lite/m 站纠偏（196 截图）：源指纹
        // 常给桌面 UA，m 页按桌面宽排版再被 fill
        // fixed 顶偏成半屏空白。lite/m 主机只认
        // 移动 UA；embed 桌面契约不动，会话 cookie
        // 同库不因 UA 切换丢登录
        let routeText = route.isEmpty
            ? (hints?.route ?? "") : route
        let host = url.host?.lowercased() ?? ""
        if accountId == "iqiyi",
           routeText == "lite"
               || routeText == "page"
               || host == "m.iqiyi.com",
           declared.contains("Windows NT")
               || declared.contains("Macintosh") {
            return ModuleHostBridge.defaultUserAgent
        }
        return declared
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
        if platformId == "tencent"
            || platformId == "iqiyi" {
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
            if primaryRoute == "embed"
                || primaryRoute == "lite" {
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
        if (platformId == "tencent"
            || platformId == "iqiyi"),
           !routeAllowed,
           ext.route == "embed"
            || ext.route == "lite" {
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
        let hasNonEmbedLine = normalizedLines.contains {
            $0.playable && $0.route != "embed"
                && !$0.route.isEmpty
        }
        // 最高清兜底标签（189）：源 hints 没给
        // qualityLabels 时 embed 内选档脚本直接
        // 收工、停在默认 720P；宿主补通用档位序
        // （锁定/试看/开通档 pickQuality 会跳过，
        // 普通 VIP 不会误点 SVIP 臻彩）
        let fallbackQualityLabels = [
            "臻彩", "蓝光", "4K", "2160P", "1440P",
            "1080P", "超清", "720P", "高清",
        ]
        var gatedHints: WebNativeHints?
        if provider.manifest.hasWebNativeHints,
           var hints = ext.nativeHints {
            // 204 首载已归一 page 时不许按旧 embed
            // borderless 清藏边框选择器，官方页边框
            // 要藏；只有真 embed 首载才清
            if (primaryBorderless
                || (hints.borderless
                    && primaryRoute == "embed")),
               !hasNonEmbedLine {
                hints.hideSelectors = []
                hints.hideChrome = false
                hints.closeSelectors = []
            }
            if hints.qualityLabels.isEmpty,
               primaryRoute == "page"
                || borderlessRoute == "embed"
                || borderlessRoute == "lite"
                || normalizedLines.contains(where: {
                    $0.playable
                        && ($0.route == "embed"
                            || $0.route == "lite")
                }) {
                hints.qualityLabels =
                    fallbackQualityLabels
            }
            hints.preloadUrls = hints.preloadUrls.filter {
                URL(string: $0)?.host.map {
                    provider.manifest.allowsHost($0)
                } ?? false
            }
            gatedHints = hints
        } else if routeAllowed,
                  primaryRoute == "page"
                    && (platformId == "tencent"
                        || platformId == "iqiyi"
                        || platformId == "youku")
                    || borderlessRoute == "embed"
                    || borderlessRoute == "lite"
                    || normalizedLines.contains(where: {
                        $0.playable
                            && ($0.route == "embed"
                                || $0.route == "lite")
                    }) {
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
        if platformId == "tencent"
            || platformId == "iqiyi" {
            gatedHints?.route = primaryRoute
            gatedHints?.borderless = primaryBorderless
        }
        var target = WebPlaybackTarget(
            url: primaryURL, title: title,
            platform: ext.platform,
            moduleId: provider.manifest.id,
            appURL: ext.appURL,
            // accountId/cookie 域兜底单槽声明
            // （193）：源没给时补本家，播放前
            // 注入会话认 VIP、关页 pullSession
            // 回传、清 cookie 只本家域不断链
            accountId: ext.accountId.isEmpty
                ? (provider.manifest
                    .singleAccountSlot?.id ?? "")
                : ext.accountId,
            cookieDomains: ext.cookieDomains.isEmpty
                ? (provider.manifest
                    .singleAccountSlot?
                    .cookieDomains ?? [])
                : ext.cookieDomains,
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
            minMainDuration: expectedAllowed
                ? ext.minMainDuration : 0)
        target.expectedDuration = expectedAllowed
            ? ext.expectedDuration : 0
        // 202 预期时长留痕：优酷截流报无预期
        // 佐证时分不清源没给/能力门控拦/调用方
        // 覆盖，进页先记一笔（只记秒数不记地址）
        if ["tencent", "iqiyi", "youku"]
            .contains(target.accountId) {
            DiaryStore.shared.add(
                "网页播放预期时长 平台="
                    + target.accountId
                    + " 源预期="
                    + "\(Int(ext.expectedDuration))秒"
                    + " 门控后="
                    + "\(Int(target.expectedDuration))秒"
                    + " 主流门槛="
                    + "\(Int(target.minMainDuration))秒"
                    + " 线路=\(target.lines.count)")
        }
        return target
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
        // 204 优酷定版网页播+宿主自绘控件：关
        // hints 自动全屏，不进系统播放器抢走
        // 快进/拖进度/倍速底栏；横屏由宿主
        // wantsLandscape 请求，画面照样铺满
        if accountId == "youku" {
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


/// nativeHints 注入脚本（爱优腾 1.0.3）：整包
/// hints 经 JSON 编码传参（选择器不拼进 JS 字符串，
/// 防模块输入跳出脚本）；CSS 每条选择器独立成规则，
/// 一条失效不拖垮整表；JS 逐个 try 容错，选不到
/// 不报错。只在目标站/cookie 域名内生效，跳去
/// 其他域名不注入。用户主动暂停后不再抢播
enum WebNativeHintsScript {
    static func make(
        target: WebPlaybackTarget,
        hints: WebNativeHints
    ) -> String? {
        var hosts = Set<String>()
        if let host = target.url.host {
            hosts.insert(host.lowercased())
        }
        // 回退原页域名也要放行：embed 失败切原页
        // 后 hints 脚本在新导航继续最高清/全屏/
        // 播放器铺满（藏边框选择器源已置空）
        if let host = target.fallbackURL?.host {
            hosts.insert(host.lowercased())
        }
        // 196 官方页回退常跨子域重定向（www→m/
        // v→m）：只认 target/fallback 精确主机时
        // hints 在官方页整段不注入，自动播/铺满
        // 全丢。按当前平台补官方根域，JS 侧仍
        // 只认本平台域，不串台
        for domain in WebStreamCapture.domains(
            for: target.accountId) {
            hosts.insert(domain)
        }
        // 多线路主机一并放行（199）：切线后
        // hints 脚本要在新线页面继续生效，
        // 只认主线/回退主机时异子域线整段不注入
        for line in target.lines {
            if let host = line.url.host {
                hosts.insert(host.lowercased())
            }
        }
        // allowedHosts 认 target/fallback 主机+
        // 本平台官方根域（回退跨子域重定向）；
        // JS 侧登录/付费页守卫（密码框/passport
        // 路径）挡铺满/点按，防盖登录入口
        let payload: [String: Any] = [
            "allowedHosts": Array(hosts).sorted(),
            "hideSelectors": hints.hideSelectors,
            "playSelectors": hints.playSelectors,
            "qualitySelectors": hints.qualitySelectors,
            "qualityItemSelectors":
                hints.qualityItemSelectors,
            "qualityLabels": hints.qualityLabels,
            "fullscreenSelectors":
                hints.fullscreenSelectors,
            "playerSelectors": hints.playerSelectors,
            "videoSelectors": hints.videoSelectors,
            "closeSelectors": hints.closeSelectors,
            // fillCss 铺满样式表（1.0.6）：需重登
            // 时 effectiveHints 已清空，播放器
            // fixed 铺满会盖住登录入口/付费墙；
            // embed 无边框照常注入（防缩角落）
            "fillCss": hints.fillCss,
            "autoPlay": hints.autoPlay,
            // 尊重源显式 false（181）：解析层缺失
            // 按开、显式 false 才关，宿主再硬编码
            // true 等于把源的关掉指令吞了；需重登
            // 时 effectiveHints 已整段降级为关
            "fullscreen": hints.fullscreen,
            "hideChrome": hints.hideChrome,
            "lockScroll": hints.lockScroll,
            "needsRelogin": target.needsRelogin,
            "route": hints.route.isEmpty
                ? target.route : hints.route,
            "borderless": hints.borderless
                || target.borderless,
            // 截流开启时网页全屏延后约 10 秒：先给
            // 截流切原生的窗口，截不到再走 178 的
            // 系统全屏/网页全屏/页内播兜底链
            "fsDelayTicks": target.captureEnabled ? 25 : 0,
            "fallbackHost": target.fallbackURL?.host ?? "",
            "fallbackPath": target.fallbackURL?.path ?? "",
            "platform": target.accountId,
            "expectedDuration": target.expectedDuration,
            "targetHost": target.url.host?.lowercased() ?? "",
            "targetPath": target.url.path,
            // 线路表（199 切线 hints 更新）：JS 按
            // 当前 URL 匹配所在线，route/borderless
            // 跟线走，不再按初始线生成后一成不变
            // （腾讯 embed→page 仍按 embed 安全
            // 模式不点中央/不全屏就是旧残余）。
            // route 未声明的线 borderless 沿用主线
            // 判定，不擅自放宽 embed 安全模式
            "lines": target.lines.map { line in
                [
                    "host": line.url.host?
                        .lowercased() ?? "",
                    "path": line.url.path(percentEncoded: true),
                    "query": line.url.query(
                        percentEncoded: true) ?? "",
                    "route": line.route,
                    "playable": line.playable,
                    "borderless": line.route == "embed"
                        ? true
                        : (line.route.isEmpty
                            ? (hints.borderless
                                || target.borderless)
                            : false),
                ] as [String: Any]
            },
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload),
            var json = String(data: data, encoding: .utf8)
        else { return nil }
        json = json.replacingOccurrences(
            of: "</", with: "<\\/")
            .replacingOccurrences(
                of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(
                of: "\u{2029}", with: "\\u2029")
        let template = #"""
        (function(){try{
        var H=__HINTS_JSON__;
        if(window.__lvguoNativeHints)return;
        var host=(location.hostname||'').toLowerCase();
        var allowed=(H.allowedHosts||[]).some(function(d){
          return host===d||host.endsWith('.'+d);});
        if(!allowed)return;
        window.__lvguoNativeHints=1;
        // 回退到原官方页后不再按无边框处理：原页
        // 播放器 fixed 铺满盖住边框（源 embed 路线
        // hideSelectors 已置空，藏边框无从做起，
        // 靠播放器铺满达到只剩画面）
        var onMainRoute=!H.targetHost
          ||(host===H.targetHost
            &&location.pathname===H.targetPath);
        var onFallback=!!(H.fallbackHost
          &&host===H.fallbackHost
          &&location.pathname===H.fallbackPath);
        // 196：回退官方页常重定向改 path，旧判定
        // 只认 fallback 精确 path，重定向后仍按
        // embed 安全模式：不点中央、不全屏、少
        // applyCSS，官方页长时间黑屏不播。现只
        // 有仍停在主路线才算无边框；一离开主路
        // 线（回退/重定向）即按官方页自动播/
        // 铺满/全屏，截流 hook 本就全 frame 在场
        // 切线 hints 更新（199）：按当前 URL
        // 匹配线路表（host+path，query 精确
        // 优先），route/borderless 跟当前线；
        // 匹配不上（官方重定向改址）回落初始
        // 判定，宿主 didCommit/didFinish 还会
        // 经 __lvguoSetLine 按切线状态纠正
        var ROUTE=H.route||'';
        var curLine=null,looseLines=[];
        (H.lines||[]).forEach(function(l){
          if(l.playable===false)return;
          if(host!==l.host
             ||location.pathname!==l.path)return;
          var q=l.query?('?'+l.query):'';
          if((location.search||'')===q)curLine=l;
          else looseLines.push(l);});
        // query 对不上只认同 host+path 且
        // route/borderless 全一致的宽松匹配，
        // 同路径多线靠 query 区分时不乱认，
        // 交宿主 __lvguoSetLine 纠正
        if(!curLine&&looseLines.length
           &&looseLines.every(function(l){
             return l.route===looseLines[0].route
               &&!!l.borderless
                 ===!!looseLines[0].borderless;}))
          curLine=looseLines[0];
        if(curLine&&curLine.route)ROUTE=curLine.route;
        // 官方重定向改址（199 核验 P1）：落点
        // 不在表内时 ROUTE 也要跟上——爱奇艺
        // lite 重定向到 www 官方页还顶 lite
        // 名，fillCss 不跳过会顶偏半屏（196）；
        // embed 重定向到官方播放页路径
        // （腾讯 /x/、优酷 /v_show/）按 page。
        // 腾讯 embed 在 txp 内重定向仍保安全
        // 模式（191/196 定口径，不放宽）
        if(!curLine&&!onMainRoute){
          if(ROUTE==='lite'
             &&host!==H.targetHost)ROUTE='page';
          else if(ROUTE==='embed'
             &&(location.pathname.indexOf('/x/')===0
               ||location.pathname
                 .indexOf('/v_show/')===0))
            ROUTE='page';
        }
        // 201 B 只认 embed 安全模式：源给
        // lite/page 标 borderless 时旧版 B=true，
        // 不点中央/关 observer/不全屏，播放钮
        // 选择器 miss 就没人点、播放器出不来
        var B=(curLine?!!curLine.borderless
          :(!!H.borderless&&!onFallback
            &&(onMainRoute
              ||(H.platform==='tencent'
                &&ROUTE==='embed'))))
          &&(ROUTE==='embed'||ROUTE==='');
        window.__lvguoSetLine=function(route,bl){
          if(route)ROUTE=route;
          B=!!bl;
          // observer/fs 闩锁对账（199 核验
          // P1）：embed→page 纠正后要装
          // observer 藏晚挂载边框、清 fsDone
          // 闩锁才能自动全屏；page→embed
          // 纠正后卸 observer 防 txp 重排
          // 循环（191 #487）
          try{
            if(B&&H.platform!=='youku')
              stopObserver();
            else if(!window.__lvguoBare)
              startObserver();
          }catch(e){}
          if(!fsWasIn)fsDone=false;
          try{applyCSS();}catch(e){}
          try{tryPlay();}catch(e){}
        };
        function startObserver(){
          if(observer||window.__lvguoBare)return;
          try{
            observer=new MutationObserver(function(){
              if(obsTimer)return;
              obsTimer=setTimeout(function(){
                obsTimer=null;applyCSS();},300);
            });
            observer.observe(
              document.documentElement,
              {childList:true,subtree:true});
          }catch(e){}
        }
        function stopObserver(){
          if(observer)try{observer.disconnect();}
          catch(e){}
          observer=null;
          if(obsTimer){clearTimeout(obsTimer);
            obsTimer=null;}
        }
        // 裸开撤干净（199）：宿主 inline 干预
        // 逐个记原值（fixed/inset/z-index/
        // 尺寸/背景/display 等），裸开时逐个
        // 还原官方原样，不只删样式表+display，
        // 也不误伤官方自己的 inline 样式
        var touched=[],touchedMap=new WeakMap();
        var touchedClass=[];
        var longhands={
          'background':['background-color',
            'background-image','background-position',
            'background-size','background-repeat'],
          'margin':['margin-top','margin-right',
            'margin-bottom','margin-left'],
          'padding':['padding-top','padding-right',
            'padding-bottom','padding-left'],
          'border':['border-width','border-style',
            'border-color'],
          'inset':['top','right','bottom','left']};
        function recordImp(el,prop){
          try{
            if(!el||!el.style)return;
            var m=touchedMap.get(el);
            if(!m){m={};touchedMap.set(el,m);}
            if(!(prop in m)){
              m[prop]=[el.style
                  .getPropertyValue(prop),
                el.style.getPropertyPriority(prop)];
              touched.push([el,prop]);}
          }catch(e){}}
        function setImp(el,prop,val){
          try{
            if(!el||!el.style)return;
            // 简写先记长写原值（199 核验 P2）：
            // 裸开 removeProperty(简写) 会连带
            // 删官方 inline 长写，逆序还原时
            // 长写在简写之后恢复不被吞
            (longhands[prop]||[]).forEach(
              function(lp){recordImp(el,lp);});
            recordImp(el,prop);
            el.style.setProperty(prop,val,'important');
          }catch(e){}}
        function touchClass(el){
          try{
            for(var i=0;i<touchedClass.length;i++)
              if(touchedClass[i][0]===el)return;
            touchedClass.push([el,el.className]);
          }catch(e){}}
        window.__lvguoRestoreBare=function(){
          window.__lvguoBare=1;
          ['lvguo-fill-css','lvguo-generic-fill']
          .forEach(function(id){
            var el=document.getElementById(id);
            if(el)el.remove();});
          for(var i=touched.length-1;i>=0;i--){
            try{
              var el=touched[i][0],prop=touched[i][1];
              var orig=touchedMap.get(el)[prop];
              if(orig[0])el.style.setProperty(
                prop,orig[0],orig[1]||'');
              else el.style.removeProperty(prop);
            }catch(e){}}
          touched=[];touchedMap=new WeakMap();
          touchedClass.forEach(function(pair){
            try{
              // 合并还原不整串覆盖（199 核验
              // P2）：官方 touch 后新增的 class
              // 保留，只补回被剥的 mini 等类名
              var cur=String(pair[0].className||'')
                .split(/\s+/).filter(Boolean);
              String(pair[1]||'').split(/\s+/)
              .forEach(function(c){
                if(c&&cur.indexOf(c)<0)cur.push(c);});
              pair[0].className=cur.join(' ');
            }catch(e){}});
          touchedClass=[];
          if(observer)try{observer.disconnect();}
          catch(e){}
        };
        function report(ev,detail){try{
          window.webkit.messageHandlers.lvguoNativeHints
            .postMessage({event:ev,
              detail:String(detail||'').slice(0,80)});
        }catch(e){}}
        function q(sels){var out=[];
          (sels||[]).forEach(function(sel){try{
            document.querySelectorAll(sel)
              .forEach(function(el){
                if(out.indexOf(el)<0)out.push(el);});
          }catch(e){}});return out;}
        function visible(el){if(!el)return false;
          var r=el.getBoundingClientRect();
          var st=getComputedStyle(el);
          return r.width>0&&r.height>0
            &&st.display!=='none'
            &&st.visibility!=='hidden'
            &&st.opacity!=='0'
            &&st.pointerEvents!=='none';}
        function clickEl(el){
          // 同安卓 390：txp 控件常只认 pointer/
          // touch 序列，裸 click 点了没反应
          try{
            ['pointerdown','mousedown','touchstart',
             'pointerup','mouseup','touchend','click']
            .forEach(function(t){try{
              var ev=t.indexOf('touch')===0
                ?new Event(t,{bubbles:true,
                  cancelable:true})
                :new MouseEvent(t,{bubbles:true,
                  cancelable:true});
              el.dispatchEvent(ev);
            }catch(e){}});
            return true;
          }catch(e){
            try{el.click();return true;}
            catch(e2){return false;}
          }
        }
        function applyFillCss(){
          // 源给铺满样式表整段注入 style 元素
          // （textContent 赋值不拼 HTML）；幂等：
          // 已注入同内容不重复写，页面改掉
          // 样式表时下一轮补回
          if(!H.fillCss)return;
          try{
            var el=document.getElementById(
              'lvguo-fill-css');
            if(!el){
              el=document.createElement('style');
              el.id='lvguo-fill-css';
              (document.head
                ||document.documentElement)
                .appendChild(el);
            }
            if(el.textContent!==H.fillCss)
              el.textContent=H.fillCss;
          }catch(e){}
        }
        var lastResizeAt=0;
        function fillGeneric(){
          // 腾讯 txp 小窗展开（同安卓 390）：内层
          // 容器/iframe 强制铺满清 max，video 祖先
          // 清 mini/小窗类名与 transform 钉死，
          // 尺寸变了发 resize 让 txp 按新容器重排
          try{
            var css='html,body{width:100%!important;'
              +'height:100%!important;margin:0!important;'
              +'padding:0!important;overflow:hidden!important;'
              +'background:#000!important}'
              +'video{width:100%!important;height:100%!important;'
              +'object-fit:contain!important;background:#000!important}'
              +'iframe{width:100%!important;height:100%!important;'
              +'border:0!important}'
              +'.txp_video_container,.txp_video,'
              +'.txp_player,.main-player-wrapper,'
              +'.main-player-container,.container-player,'
              +'#player,.youku-player,.youku-player-container,'
              +'.player-container,.player-wrap,.iqp-player,'
              +'.iqp-player-container,.m-player,.video-player'
              +'{width:100%!important;'
              +'height:100%!important;'
              +'max-width:none!important;'
              +'max-height:none!important;'
              +'margin:0!important}';
            var el=document.getElementById(
              'lvguo-generic-fill');
            if(!el){
              el=document.createElement('style');
              el.id='lvguo-generic-fill';
              (document.head
                ||document.documentElement)
                .appendChild(el);
            }
            if(el.textContent!==css)el.textContent=css;
            document.querySelectorAll('iframe')
              .forEach(function(fr){
                var r=fr.getBoundingClientRect();
                if(r.width>40&&r.height>40){
                  if(H.platform==='youku'){
                    setImp(fr,'position','fixed');
                    setImp(fr,'inset','0');
                    setImp(fr,'z-index','2147483000');
                  }
                  setImp(fr,'width','100%');
                  setImp(fr,'height','100%');
                  setImp(fr,'border','0');
                }
              });
            var v=videoEl();
            if(v){
              var n=v.parentElement,hops=0;
              while(n&&n!==document.body
                    &&n!==document.documentElement
                    &&hops<10){
                hops++;
                try{
                  if(typeof n.className==='string'
                     &&/mini|small|float|pip|corner/i
                       .test(n.className)){
                    touchClass(n);
                    n.className=n.className.replace(
                      /\S*(mini|small|float|pip|corner)\S*/gi,
                      '');
                  }
                }catch(e){}
                setImp(n,'max-width','none');
                setImp(n,'max-height','none');
                setImp(n,'transform','none');
                // 优酷 embed 铺满（196 截图）：播放器
                // 容器按桌面尺寸缩在画面中央、上下
                // 大黑边且网页控件外露。优酷/爱奇艺
                // 官方页把 video 祖先链钉满视口；
                // 腾讯 embed 安全模式不加此干预
                if(H.platform==='youku'
                   ||(H.platform==='iqiyi'&&!B)){
                  setImp(n,'position','fixed');
                  setImp(n,'inset','0');
                  setImp(n,'width','100vw');
                  setImp(n,'height','100dvh');
                  setImp(n,'margin','0');
                  setImp(n,'background','#000');
                }
                n=n.parentElement;
              }
              // embed 不发合成 resize（191 日记
              // #487 腾讯 embed 加载完约 1.7 秒
              // EXC_BREAKPOINT 闪退）：txp 按合成
              // resize 反复重排播放器是高危干预，
              // embed 本身铺满不需要；原页小窗
              // 展开仍发
              if(!B&&Date.now()-lastResizeAt>1500){
                lastResizeAt=Date.now();
                window.dispatchEvent(
                  new Event('resize'));
              }
            }
          }catch(e){}
        }
        function loginPage(){
          return /login|passport|pay|vip.*open/i
              .test(location.pathname)
            ||!!document.querySelector(
              'input[type="password"]');}
        function applyCSS(){
          // 裸开兜底（198 腾讯无画面）：宿主置
          // __lvguoBare 后停藏边框/铺满干预，
          // 官方页原样呈现先出画面
          if(window.__lvguoBare)return;
          if(loginPage())return;
          // 需重登/源关掉原生化时不铺满不藏边框
          // （181）：登录入口与付费墙要能点能滚；
          // 无边框 embed 照常铺满防缩角落
          if(H.needsRelogin)return;
          if(!H.hideChrome&&!H.lockScroll
             &&!H.fullscreen&&!B
             &&H.platform!=='youku'
             &&H.platform!=='iqiyi')return;
          // 爱奇艺 fill 纠偏（196）：源 fillCss 多
          // 按桌面 embed 容器写死偏移，回退官方
          // 页再套会把画面顶偏半屏；官方页只用
          // 通用铺满，embed 主路线照常认源表
          if(!(H.platform==='iqiyi'
             &&ROUTE!=='embed'))
            applyFillCss();
          fillGeneric();
          // inline style 逐元素设，不拼样式表文本
          // （防选择器 CSS 注入）；藏之前跳过视频
          // 本体/含视频的容器，防误藏成黑屏
          try{
            setImp(document.documentElement,
              'background','#000');
            if(document.body){
              setImp(document.body,
                'background','#000');
              if(!B){
                setImp(document.body,'margin','0');
                setImp(document.body,'padding','0');}
              if(H.lockScroll)setImp(document.body,
                'overflow','hidden');}
          }catch(e){}
          if(H.hideChrome&&!B){
          // 197 先保证能播：官方页播放器常晚挂载
          // video，藏边框先到时容器内还没有
          // video，只查 video 会把播放器容器整
          // 个藏掉、播放钮永远不出现（腾讯 page
          // 路线加载完黑屏不播嫌疑）。含
          // iframe/canvas 或命中/包含播放器选择
          // 器的容器一律不藏，边框藏不干净也
          // 不能藏掉播放器
          var playerBoxes=q(H.playerSelectors);
          q(H.hideSelectors).forEach(function(el){
            try{
              if(el.tagName==='VIDEO'
                 ||el.tagName==='HTML'
                 ||el.tagName==='BODY')return;
              var protect=!!(el.querySelector
                 &&el.querySelector(
                   'video,iframe,canvas'));
              if(!protect){
                var ident=String(el.className||'')
                  +' '+String(el.id||'');
                if(/player|txp|iqp/i.test(ident))
                  protect=true;
              }
              if(!protect)
              for(var pi=0;pi<playerBoxes.length;pi++){
                if(el===playerBoxes[pi]
                   ||(el.contains
                      &&el.contains(playerBoxes[pi]))){
                  protect=true;break;}
              }
              if(protect){
                // 已藏恢复：播放器晚挂载进先前被
                // 藏的容器，清掉 display:none，
                // 不然保护只防新藏、黑屏照旧
                if(el.style.display==='none'){
                  recordImp(el,'display');
                  el.style.removeProperty('display');}
                return;
              }
              setImp(el,'display','none');
            }catch(e){}});}
          // 同安卓 390 真机结论：embed 也要铺满
          // ——txp 内层容器按原始尺寸钉死缩在
          // 角落，只靠 fillCss（旧源无）不够；
          // 播放器 fixed 铺满+video 100% 通用兜底
          if(H.hideChrome||H.fullscreen||B)
          q(H.playerSelectors).forEach(function(el){
            try{
              // 201 腾讯/爱奇艺播放器出不来：空
              // 播放器容器（video 晚挂载）先被
              // fixed 铺满+黑底钉死，盖住页面上
              // 真正的封面/播放钮，播放器永远出
              // 不来。只钉已含 video/iframe/canvas
              // 的容器，空容器原样留给官方挂载
              if(el.tagName!=='VIDEO'&&!B
                 &&!(el.querySelector
                      &&el.querySelector(
                        'video,iframe,canvas')))
                return;
              setImp(el,'position','fixed');
              setImp(el,'inset','0');
              setImp(el,'width','100%');
              setImp(el,'height','100%');
              setImp(el,'max-width','none');
              setImp(el,'max-height','none');
              setImp(el,'z-index','2147483000');
              setImp(el,'background','#000');
            }catch(e){}});
          q(H.videoSelectors).forEach(function(el){
            try{
              if(el.tagName!=='VIDEO')return;
              setImp(el,'width','100%');
              setImp(el,'height','100%');
              setImp(el,'object-fit','contain');
              setImp(el,'background','#000');
            }catch(e){}});
        }
        var wasPlaying=false,userPaused=false;
        var qualityClickAt=0,playingReported=false;
        var playingAt=0;
        document.addEventListener('playing',function(){
          wasPlaying=true;userPaused=false;
          if(!playingAt)playingAt=Date.now();
          if(!playingReported){
            playingReported=true;
            report('playing','');
          }},true);
        document.addEventListener('pause',function(e){
          var v=e.target;
          // 切清晰度后 2 秒内的 pause 是换档不是
          // 用户暂停，不闩死补播/全屏
          if(Date.now()-qualityClickAt<2000)return;
          if(v&&v.currentTime>0
             &&!v.ended&&!v.seeking)userPaused=true;
        },true);
        // 宿主底栏暂停闩（203 核验 P1）：video
        // 在 iframe 时 pause 事件进不了主 frame，
        // 控件脚本 postMessage 通知主 frame 闩死
        // 补播/全屏，用户点播放再解闩
        window.addEventListener('message',function(e){
          if(e.data==='lvguoUserPaused:1'){
            userPaused=true;
            window.__lvguoUserPaused=true;
          }else if(e.data==='lvguoUserPaused:0'){
            userPaused=false;
            window.__lvguoUserPaused=false;
          }
        });
        function videoEl(){
          var vs=q(H.videoSelectors);
          for(var i=0;i<vs.length;i++){
            if(vs[i].tagName==='VIDEO')return vs[i];}
          var all=document.querySelectorAll('video');
          var best=null,bestArea=-1;
          all.forEach(function(v){
            var r=v.getBoundingClientRect();
            var a=r.width*r.height
              +(v.paused?0:100000000);
            if(a>bestArea){bestArea=a;best=v;}
          });
          if(best)return best;
          // video 藏同源 iframe 里（腾讯 txp）进去
          // 找；跨域取不到靠 fillGeneric 放大 iframe
          var frames=document.querySelectorAll('iframe');
          for(var j=0;j<frames.length;j++){
            try{
              var fd=frames[j].contentDocument;
              var fv=fd&&fd.querySelector('video');
              if(fv)return fv;
            }catch(e){}
          }
          return null;
        }
        function closePopups(){
          if(window.__lvguoBare)return;
          if(B||H.needsRelogin||tick>30)return;
          var players=q(H.playerSelectors);
          q(H.closeSelectors).forEach(function(el){
            if(el.dataset&&el.dataset.lvguoClosed)return;
            if(!visible(el))return;
            var r=el.getBoundingClientRect();
            if(r.width>140||r.height>140)return;
            for(var i=0;i<players.length;i++){
              if(players[i].contains(el))return;}
            if(el.dataset)el.dataset.lvguoClosed='1';
            clickEl(el);
          });
        }
        var playClicks=0,lastPlayClickAt=0;
        var mutedTried=false;
        // 静音所有权（201 优酷无声）：宿主静音
        // 起播的元素打标记，播稳后宿主负责开声
        // （muted+volume 一起恢复、多次重试），
        // 用户自己静音的不抢。旧版只恢复 muted
        // 不恢复 volume，哨兵把 volume 设 0 后
        // 开了 muted 仍无声、音量键像没反应
        function ensureAudible(v){
          try{
            if(!v||!v.__lvguoAutoMuted||userPaused)
              return;
            if(v.paused||v.ended)return;
            if(v.volume===0)v.volume=1;
            if(v.muted)v.muted=false;
            if(!v.muted&&v.volume>0)
              v.__lvguoAutoMuted=false;
          }catch(e){}
        }
        // 通用播放钮兜底（197）：源 playSelectors
        // 与现行官方页对不上时宿主补常见命名，
        // 只点可见、文案不带开通/登录/试看的，
        // 不点付费墙/登录入口冒充播放
        var genericPlaySelectors=[
          '.txp_btn_play','[class*="btn_play"]',
          '[class*="play_btn"]','[class*="play-btn"]',
          '[class*="playBtn"]','[class*="btn-play"]',
          '[class*="play-button"]',
          '[class*="playButton"]',
          '[aria-label*="播放"]','[title*="播放"]'];
        function paywallText(el){
          var tx=((el.textContent||'').slice(0,60))
            +' '+String(el.getAttribute
              &&el.getAttribute('aria-label')||'')
            +' '+String(el.getAttribute
              &&el.getAttribute('title')||'');
          return /开通|登录|试看|会员|打开App|下载/
            .test(tx);
        }
        function playButton(){
          var cands=q(H.playSelectors)
            .concat(q(genericPlaySelectors))
            .filter(visible);
          for(var i=0;i<cands.length;i++){
            if(paywallText(cands[i]))continue;
            var r=cands[i].getBoundingClientRect();
            if(r.width>420||r.height>420)continue;
            return cands[i];
          }
          return null;
        }
        function clickPlayTarget(v){
          if(playClicks>=24
             ||Date.now()-lastPlayClickAt<=1200)
            return;
          var btn=playButton();
          if(btn&&clickEl(btn)){
            playClicks++;
            lastPlayClickAt=Date.now();
            report('playclick','button');
            return;
          }
          // embed 不合成点中央（191 #487）：
          // txp 中央合成 pointer/touch 序列
          // 可能触发手势层异常；embed 靠
          // v.play()+官方播放钮+源 injectScript
          if(B)return;
          // 同安卓 390：选择器全 miss 点播放器
          // 中央（大播放钮/封面层常只认中央点按）
          var box=q(H.playerSelectors)
            .filter(visible)[0]||v;
          if(!box)return;
          var r=box.getBoundingClientRect();
          if(r.width>80&&r.height>60){
            var hit=document.elementFromPoint(
              r.left+r.width/2,r.top+r.height/2);
            // 中央命中付费墙/登录/打开App浮层
            // 绝不点（197核验P1）：先保证能播
            // 不是乱点，点错比不点更招风控
            if(hit&&!paywallText(hit)
               &&clickEl(hit)){
              playClicks++;
              lastPlayClickAt=Date.now();
              report('playclick','center');
            }
          }
        }
        function tryPlay(){
          if(!H.autoPlay||userPaused
             ||window.__lvguoUserPaused
             ||loginPage())return;
          var v=videoEl();
          // 197 腾讯 page 路线根因：官方页先摆
          // 封面/播放钮、点了才创建 video，旧版
          // 无 video 直接 return，播放钮永远没
          // 人点、截流零候选、16/25 秒看守摆
          // 重试。无 video 先点播放钮/中央，
          // 先保证能播，其他再修
          if(!v){clickPlayTarget(null);return;}
          if(!v.paused&&!v.ended){
            ensureAudible(v);return;}
          try{var pr=v.play();
            if(pr&&pr.catch)pr.catch(function(){
              // 有声自动播被拒时静音先播起来
              // （先能播），播稳后试恢复声音；
              // 恢复被拒不强求，用户点画面可开
              if(mutedTried||v.muted||userPaused)
                return;
              mutedTried=true;
              try{v.__lvguoAutoMuted=true;
                v.muted=true;
                var p2=v.play();
                if(p2&&p2.catch)p2.catch(
                  function(){});
                [800,2500,5000].forEach(function(ms){
                  setTimeout(function(){
                    ensureAudible(v);},ms);});
              }catch(e){}
            });
          }catch(e){}
          if(v.paused)clickPlayTarget(v);
        }
        var qualityDone=false,qualityRounds=0;
        var qualityClicks={},qualityStartAt=Date.now();
        function verifyQuality(label){
          var want=String(label||'')
            .replace(/\s+/g,'').toLowerCase();
          // 选中态文案命中即验过
          var items=q(H.qualityItemSelectors);
          for(var i=0;i<items.length;i++){
            var el=items[i];
            var cls=String(el.className||'')
              .toLowerCase();
            var text=(el.textContent||'')
              .replace(/\s+/g,'').toLowerCase();
            if(text.indexOf(want)===0
               &&(cls.indexOf('selected')>=0
                  ||cls.indexOf('active')>=0
                  ||cls.indexOf('current')>=0
                  ||(el.getAttribute
                     &&el.getAttribute(
                       'aria-selected')==='true')))
              return true;
          }
          // 无选中态可读时看视频实际高度：
          // 标签含数字档按高度门槛，蓝光/臻彩/
          // 超清等文字档无法从高度反推，不误判
          // 失败（点击已发、菜单已关视为生效）
          var v=videoEl();
          var h=v?(v.videoHeight||0):0;
          if(!h)return true;
          if(want.indexOf('2160')>=0
             ||want.indexOf('4k')>=0)
            return h>=1600;
          if(want.indexOf('1440')>=0)return h>=1200;
          if(want.indexOf('1080')>=0)return h>=900;
          if(want.indexOf('720')>=0)return h>=600;
          if(want.indexOf('480')>=0)return h>=420;
          return true;
        }
        function pickQuality(items){
          var labels=H.qualityLabels||[];
          for(var i=0;i<labels.length;i++){
            var want=labels[i].replace(/\s+/g,'')
              .toLowerCase();
            for(var j=0;j<items.length;j++){
              var el=items[j];
              var text=(el.textContent||'')
                .replace(/\s+/g,'').toLowerCase();
              if(text.indexOf(want)!==0)continue;
              var cls=String(el.className||'')
                .toLowerCase();
              // 已选中不重点（防重开菜单/重启流）
              if(cls.indexOf('selected')>=0
                 ||cls.indexOf('active')>=0
                 ||cls.indexOf('current')>=0
                 ||(el.getAttribute
                   &&el.getAttribute('aria-selected')
                     ==='true')){
                qualityDone=true;return true;}
              // 锁定档跳过回落下一档：锁类名/试看/
              // 开通文案（VIP 角标本身不排除，会员
              // 已开通时也带）
              var rawText=el.textContent||'';
              if(cls.indexOf('lock')>=0
                 ||rawText.indexOf('试看')>=0
                 ||rawText.indexOf('开通')>=0
                 ||rawText.indexOf('升级')>=0
                 ||(el.querySelector
                   &&el.querySelector(
                     '[class*="lock"]')))continue;
              if(el.disabled
                 ||(el.getAttribute
                   &&el.getAttribute('aria-disabled')
                     ==='true')
                 ||cls.indexOf('disabled')>=0
                 ||cls.indexOf('disable')>=0)continue;
              if(clickEl(el)){
                // 点击不算成功（181）：1.6 秒后验
                // 选中态/视频实际高度，验不过清
                // done 重试（每档最多点 3 次防死循
                // 环），旧版点了就收工常停在低档
                qualityDone=true;
                qualityClickAt=Date.now();
                var wantLabel=labels[i];
                qualityClicks[wantLabel]=
                  (qualityClicks[wantLabel]||0)+1;
                setTimeout(function(){
                  if(verifyQuality(wantLabel)){
                    report('quality',wantLabel);
                  }else if(
                    (qualityClicks[wantLabel]||0)<3){
                    qualityDone=false;
                    qualityRounds=0;
                  }else{
                    report('quality',
                      wantLabel+'未验过');
                  }
                },1600);
                return true;}
            }
          }
          return false;
        }
        function tryQuality(){
          if(window.__lvguoBare)return;
          if(loginPage())return;
          // 开播稳定 6 秒后才选清（191 #487）：
          // 旧版 tick6/15 未播就点清晰度菜单，
          // 腾讯 embed 加载完约 1.7 秒闪退正落
          // 在这个窗口；先给截流切原生窗口，
          // 截不到再选最高清，画质不丢
          if(!wasPlaying||!playingAt
             ||Date.now()-playingAt<6000)return;
          // 轮次只数真点了菜单的尝试（181）：旧
          // 版每 400ms 空转也计数，12 轮 5 秒就
          // 收工，菜单晚挂载永远选不上；改 90
          // 秒时限 + 30 次真尝试双上限
          if(qualityDone||qualityRounds>=30
             ||Date.now()-qualityStartAt>90000)
            return;
          if(!(H.qualityLabels||[]).length){
            qualityDone=true;return;}
          var items=q(H.qualityItemSelectors)
            .filter(visible);
          if(!items.length){
            // 通用兜底（同安卓 390）：播放器内
            // 短文案清晰度档位元素
            var scope=q(H.playerSelectors)
              .filter(visible)[0]||document;
            try{
              scope.querySelectorAll(
                'li,button,div,span,a')
              .forEach(function(el){
                if(items.length>=80)return;
                var t=(el.textContent||'').trim();
                if(t&&t.length<=20&&visible(el)
                   &&/4K|臻彩|蓝光|1080|超清|720|高清|流畅|标清/
                     .test(t)
                   &&q(H.qualitySelectors)
                     .indexOf(el)<0)items.push(el);
              });
            }catch(e){}
          }
          if(items.length&&pickQuality(items))return;
          var btn=q(H.qualitySelectors)
            .filter(visible)[0];
          if(!btn){
            var scope2=q(H.playerSelectors)
              .filter(visible)[0]||document;
            try{
              var cands=scope2.querySelectorAll(
                'button,div,span,a,li');
              for(var ci=0;ci<cands.length;ci++){
                var ct=(cands[ci].textContent||'')
                  .trim();
                if(ct.length<=12&&visible(cands[ci])
                   &&/清晰度|画质|quality|1080P|720P|超清|高清|蓝光/i
                     .test(ct)){btn=cands[ci];break;}
              }
            }catch(e){}
          }
          if(!btn)return;
          qualityRounds++;
          if(!clickEl(btn))return;
          setTimeout(function(){
            var opened=q(H.qualityItemSelectors)
              .filter(visible);
            if(!pickQuality(opened)){
              clickEl(btn);}
          },400);
        }
        var fsDone=false,fsAttempts=0,fsWasIn=false;
        // 用户主动退出全屏后不抢回（181）：进过
        // 全屏又退出 = 用户意图，闩死不再重试；
        // 从没进去的失败才允许有限重试
        document.addEventListener(
          'fullscreenchange',function(){
            if(document.fullscreenElement)fsWasIn=true;
            else if(fsWasIn)fsDone=true;
          });
        document.addEventListener(
          'webkitfullscreenchange',function(){
            if(document.webkitFullscreenElement)
              fsWasIn=true;
            else if(fsWasIn)fsDone=true;
          });
        function tryFullscreen(){
          if(window.__lvguoBare)return;
          if(loginPage())return;
          // embed 不自动进系统/网页全屏（191
          // #487）：embed 已 fixed 铺满就是全
          // 屏画面，webkitEnterFullscreen 走
          // UI 进程全屏控制器是闪退高危路径；
          // 真播放器靠截流切原生，用户也可点
          // 官方全屏钮。原页/lite 照常
          if(B&&H.platform!=='youku'){
            fsDone=true;return;}
          if(!H.fullscreen||fsDone||userPaused)return;
          if(tick<(H.fsDelayTicks||0))return;
          if(!qualityDone&&qualityRounds<2)return;
          var v=videoEl();
          if(!v||v.paused||v.ended)return;
          // 201 优酷：静音态不进系统全屏（进去
          // 继承静音、声音调不了），先开声下一轮
          // 再全屏；分段短时长（<=420 且预期更长
          // 或未知）不进系统播放器，进去只显示
          // 几分钟、段尾刷新。留页内等整集时长/
          // 截流切原生，整集确认后再全屏
          ensureAudible(v);
          if(v.__lvguoAutoMuted)return;
          var vd=v.duration;
          var exp=H.expectedDuration||0;
          if(vd&&isFinite(vd)&&vd<900
             &&!(exp>0&&exp<900
                  &&Math.abs(vd-exp)
                    <=Math.max(exp*0.25,120)))
            return;
          if(v.webkitDisplayingFullscreen
             ||document.fullscreenElement){
            fsDone=true;fsWasIn=true;return;}
          fsDone=true;fsAttempts++;
          // 3 秒后仍没进全屏且没进过：放行重试
          // （最多 3 次），旧版一次失败永久页内
          setTimeout(function(){
            try{
              if(!fsWasIn&&fsAttempts<3
                 &&!v.webkitDisplayingFullscreen
                 &&!document.fullscreenElement)
                fsDone=false;
            }catch(e){}
          },3000);
          try{
            // 优先系统原生播放器全屏；1.2 秒没真
            // 进全屏退网页全屏钮，再不行页内播，
            // 谁能播用谁，不卡在黑屏等（178）
            if(v.webkitEnterFullscreen){
              v.webkitEnterFullscreen();
              report('fullscreen','native');
              setTimeout(function(){
                try{
                  if(v.webkitDisplayingFullscreen
                     ||document.fullscreenElement)
                    return;
                  var fsBtn2=q(H.fullscreenSelectors)
                    .filter(visible)[0];
                  if(fsBtn2&&clickEl(fsBtn2)){
                    report('fullscreen','button');
                    return;}
                  report('fullscreen','inline');
                }catch(e){}
              },1200);
              return;}
            var fsBtn=q(H.fullscreenSelectors)
              .filter(visible)[0];
            if(fsBtn&&clickEl(fsBtn)){
              report('fullscreen','button');
              // 合成 click 可能被手势要求拒绝且无声
              // 失败：1.2 秒未进全屏回落 video 全屏
              setTimeout(function(){
                try{
                  if(document.fullscreenElement
                     ||v.webkitDisplayingFullscreen)
                    return;
                  if(v.webkitEnterFullscreen)
                    v.webkitEnterFullscreen();
                }catch(e){}
              },1200);
              return;}
            if(v.webkitEnterFullscreen){
              v.webkitEnterFullscreen();
              report('fullscreen','video');return;}
            var p=q(H.playerSelectors)
              .filter(visible)[0]||v;
            if(p.requestFullscreen){
              var pr=p.requestFullscreen();
              if(pr&&pr.catch)pr.catch(function(){});
              report('fullscreen','player');}
          }catch(e){}
        }
        applyCSS();
        document.addEventListener('DOMContentLoaded',
          function(){applyCSS();closePopups();
            report('applied',
              'hide='+q(H.hideSelectors).length);});
        var obsTimer=null,observer=null;
        // embed 不装 MutationObserver（191
        // #487）：txp 播放器 DOM 高频变动，
        // 观察器+applyCSS 改样式形成重排
        // 循环；embed 铺满靠 fillCss 静态表
        // +前几轮 applyCSS，不需要观察器
        if(!B||H.platform==='youku')
          startObserver();
        var tick=0;
        var timer=setInterval(function(){
          tick++;
          // 寿命 30 秒 → 约 3 分钟（181）：慢网/
          // 广告后正片菜单晚挂载也要选得上最高
          // 清；75 tick 后降到 2 秒一轮只做选清/
          // 全屏/补播，不再每 400ms 全页 applyCSS
          var slow=tick>75;
          if(slow&&tick%5!==0)return;
          // embed 只前 10 轮 applyCSS（191
          // #487）：铺满定型后不再每 400ms
          // 改 txp 播放器样式防重排循环
          if(!slow&&(!B||tick<=10
             ||H.platform==='youku')){
            applyCSS();closePopups();}
          tryPlay();
          // 同安卓 390 节奏：400ms 轮询，一播就
          // 选最高清（不等固定秒数），选完/试满
          // 2 轮即全屏，加载快不干等
          if(wasPlaying)tryQuality();
          if(wasPlaying)tryFullscreen();
          if((qualityDone&&fsDone&&tick>75)
             ||tick>=450){clearInterval(timer);
            if(observer)observer.disconnect();}
        },400);
        }catch(e){}})();
        """#
        return template.replacingOccurrences(
            of: "__HINTS_JSON__", with: json)
    }

    /// nativeHints.injectScript 执行包装（新口
    /// 径）：脚本清洗在解析侧（限长/拒网络/存
    /// 储/cookie/动态执行），本文件执行前再门
    /// 控——只三平台账号槽位、只目标/回退主机
    /// （及子域）、只主框架、每页一次；需重登
    /// 时 effectiveHints 已清空整段不执行（铺
    /// 满类脚本会盖登录入口）。任一门控不过回
    /// nil 不注入。字段/清洗/解析在 ModuleModels
    /// （WebNativeHints.injectScript）
    static func injectScriptSource(
        target: WebPlaybackTarget,
        hints: WebNativeHints
    ) -> String? {
        let script = hints.injectScript
            .trimmingCharacters(
                in: .whitespacesAndNewlines)
        guard !script.isEmpty, script.count <= 32768,
              !target.needsRelogin,
              ["tencent", "iqiyi", "youku"]
                  .contains(target.accountId),
              hints.platform.isEmpty
                  || hints.platform == target.accountId
        else { return nil }
        var hosts = Set<String>()
        if let host = target.url.host {
            hosts.insert(host.lowercased())
        }
        if let host = target.fallbackURL?.host {
            hosts.insert(host.lowercased())
        }
        for domain in WebStreamCapture.domains(
            for: target.accountId) {
            hosts.insert(domain)
        }
        guard !hosts.isEmpty,
              let data = try? JSONSerialization.data(
                  withJSONObject: Array(hosts).sorted()),
              let hostsJSON = String(
                  data: data, encoding: .utf8)
        else { return nil }
        return """
        (function(){try{
        if(window.__lvguoHintsInject)return;
        if(window.top!==window)return;
        var host=(location.hostname||'').toLowerCase();
        var allowed=\(hostsJSON).some(function(d){
          return host===d||host.endsWith('.'+d);});
        if(!allowed)return;
        window.__lvguoHintsInject=1;
        try{
        \(target.accountId == "youku"
          ? "try{Element.prototype"
            + ".requestFullscreen=function(){};"
            + "if(window.HTMLVideoElement)"
            + "HTMLVideoElement.prototype"
            + ".webkitEnterFullscreen=function(){};"
            + "}catch(e){}"
          : "")
        \(script)
        }catch(e){}
        }catch(e){}})();
        """
    }
}

/// 爱优腾截流进原生播放器（179，用户定：改播放器
/// 不要绕路、每个平台都是；VIP 会话认到主流无
/// 广告）。官方页照常加载（登录会话在模块 cookie
/// 库里），document-start hook 只读官方已发的
/// 取流响应抽主流（不重发取流接口防风控），原生
/// 侧验总时长滤贴片/分片/预告，验过切原生
/// PlayerPage（系统优先、内置兜底，178 选核
/// 口径不变）；截不到/验不过留现有网页播放，
/// 不卡黑屏。日记只记状态（平台/类型/时长/
/// 画质/条数），完整 URL 与 cookie 永不进日记
enum WebStreamCapture {
    static let adHosts = [
        "doubleclick.net", "googlesyndication.com",
        "google-analytics.com", "googletagmanager.com",
        "googleadservices.com", "adservice.google.com",
        "amazon-adsystem.com", "scorecardresearch.com",
        "ads.yahoo.com", "cnzz.com", "umeng.com",
        "growingio.com", "sensorsdata.cn",
        "talkingdata.com",
    ]

    /// 单平台域名（cookie 隔离）：三平台共用一
    /// 个模块库/截流通道，作用域必须按当前账号
    /// 槽位收窄——旧版三家域全放行，腾讯页里混
    /// 进爱奇艺 frame 也能截流/带 cookie 串台
    static func domains(for accountId: String) -> [String] {
        switch accountId {
        case "tencent": return ["qq.com"]
        case "iqiyi": return ["iqiyi.com", "qiyi.com"]
        case "youku": return ["youku.com"]
        default: return []
        }
    }

    static func hostInScope(
        _ host: String?, accountId: String
    ) -> Bool {
        guard let host = host?.lowercased(),
              !host.isEmpty else { return false }
        return domains(for: accountId).contains {
            host == $0 || host.hasSuffix("." + $0)
        }
    }

    /// 源声明 cookieDomains 与本平台域求交：声明
    /// 里混了别家域名一律剔除（源串了不认）。
    /// declaredOnly=false 且求交为空时回落本平台
    /// 域（源没声明/全串时仍有本平台口径）；
    /// declaredOnly=true 时空就是空，调用方关功能
    static func scopedCookieDomains(
        _ declared: [String], accountId: String,
        declaredOnly: Bool = false
    ) -> [String] {
        let mine = domains(for: accountId)
        guard !mine.isEmpty else { return [] }
        var seen = Set<String>()
        let scoped = declared.compactMap {
            raw -> String? in
            let domain = raw.lowercased()
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: "."))
            guard !domain.isEmpty,
                  mine.contains(where: {
                      domain == $0
                          || domain.hasSuffix("." + $0)
                  }),
                  seen.insert(domain).inserted
            else { return nil }
            return domain
        }
        if scoped.isEmpty, !declaredOnly {
            return mine
        }
        return scoped
    }

    /// 试看标记（URL/清单文本）：命中即试看流，
    /// 绝不切本地、不验流发请求，继续等正片。
    /// 宁可误伤文件名带 preview 的正片留网页
    /// （fail-closed），不许试看抢切进本地
    static func hasTrialMarker(
        url: URL?, playlist: String
    ) -> Bool {
        let markers = [
            "trial", "preview", "试看", "shikan",
            "trywatch", "try_see", "trysee",
            "freeview", "free_view",
        ]
        if let url {
            let text = url.absoluteString.lowercased()
            if markers.contains(where: text.contains) {
                return true
            }
        }
        if !playlist.isEmpty {
            // 清单只扫头尾各 64K：标记多在注释/
            // 首尾分片名，全扫 700K 浪费
            let head = playlist.prefix(65536)
            let tail = playlist.suffix(65536)
            let text = (head + tail).lowercased()
            if markers.contains(where: text.contains) {
                return true
            }
        }
        return false
    }

    static func isAdHost(_ host: String) -> Bool {
        let host = host.lowercased()
        return adHosts.contains {
            host == $0 || host.hasSuffix("." + $0)
        }
    }

    enum Kind {
        case hls
        case dash
        case mp4
    }

    /// 流分类器（同安卓 421）：按 path 扩展名或
    /// 路径段名判定——优酷清单 /playlist/m3u8 无点
    /// 扩展名、腾讯/爱奇艺主流藏 API JSON 由 hook
    /// 抽出后同样过这里；query 里偶然出现的扩展名
    /// 不认，.ts/.m4s 分片不认
    static func kind(for url: URL) -> Kind? {
        let path = url.path.lowercased()
        let segments = path.split(separator: "/")
            .map(String.init)
        if path.hasSuffix(".m3u8")
            || segments.contains("m3u8") {
            return .hls
        }
        if path.hasSuffix(".mpd")
            || segments.contains("mpd") {
            return .dash
        }
        if path.hasSuffix(".mp4") { return .mp4 }
        return nil
    }

    static func isManifest(_ url: URL) -> Bool {
        // DASH 不算可播清单（181，系统内核不播）
        kind(for: url) == .hls
    }

    /// 画质档位（同安卓 420/421）：高度优先，
    /// 无高度按码率，无信号默认 1080（时长已验
    /// 正片才走到这里）
    static func quality(height: Int, bandwidth: Int64) -> Int {
        if height >= 1800 { return 2160 }
        if height >= 1260 { return 1440 }
        if height >= 900 { return 1080 }
        if height >= 600 { return 720 }
        if height >= 420 { return 480 }
        if height > 0 { return 360 }
        if bandwidth >= 8_000_000 { return 2160 }
        if bandwidth >= 4_000_000 { return 1080 }
        if bandwidth >= 1_500_000 { return 720 }
        if bandwidth > 0 { return 480 }
        return 1080
    }

    /// 模块 cookie 库里与流地址域名匹配的 cookie
    /// 串（VIP 会话随主流带进原生播放器）：只读
    /// 本机持久化库、不向平台发请求；串只进请求
    /// 头内存，不落盘不进日记。双重收窄（cookie
    /// 隔离）：cookie 域既要匹配流域名，又要落
    /// 在本平台 cookieDomains∩平台域内——三平
    /// 台共用一个库，只按流域名匹配时源声明串
    /// 了/流域名在别家域下都会把别家会话带出去。
    /// 流域名不在本平台域（CDN）自然回空，靠签
    /// 名 URL 播，不硬带会话
    static func cookieHeader(
        moduleId: String, url: URL,
        accountId: String, cookieDomains: [String]
    ) async -> String {
        guard let host = url.host?.lowercased(),
              hostInScope(host, accountId: accountId)
        else { return "" }
        // 源声明了 cookieDomains 就只认求交结果：
        // 声明全是别家域名 = 串平台，整串不带，
        // 不回落本平台域硬带会话；未声明才回落
        let scoped = scopedCookieDomains(
            cookieDomains, accountId: accountId,
            declaredOnly: !cookieDomains.isEmpty)
        guard !scoped.isEmpty else { return "" }
        let store = ModuleWebDataStore.store(
            for: moduleId).httpCookieStore
        var pairs: [String] = []
        var seen = Set<String>()
        for cookie in await store.allCookies() {
            let domain = cookie.domain.lowercased()
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: "."))
            guard host == domain
                    || host.hasSuffix("." + domain),
                  scoped.contains(where: {
                      domain == $0
                          || domain.hasSuffix("." + $0)
                  })
            else { continue }
            if cookie.isSecure,
               url.scheme?.lowercased() != "https" {
                continue
            }
            if let expires = cookie.expiresDate,
               expires < Date() {
                continue
            }
            if !cookie.path.isEmpty, cookie.path != "/",
               !url.path.hasPrefix(cookie.path) {
                continue
            }
            // 头注入防线：名/值带分号换行的一律
            // 不拼进请求头；同名同域去重
            guard !cookie.name.isEmpty,
                  !cookie.name.contains(where: {
                      $0 == ";" || $0 == "=" || $0 == " "
                          || $0 == "\r" || $0 == "\n"
                  }),
                  !cookie.value.contains(where: {
                      $0 == ";" || $0 == "\r" || $0 == "\n"
                  }),
                  seen.insert(
                      domain + "|" + cookie.name).inserted
            else { continue }
            pairs.append("\(cookie.name)=\(cookie.value)")
        }
        return pairs.joined(separator: "; ")
    }
}

/// 一条验过的主流候选：变体 + 实测总时长 +
/// 是否清单（发布时清单池优先于 mp4 分片嫌疑）
struct CapturedStreamCandidate {
    var variant: PlaybackVariant
    var duration: Double
    var isManifest: Bool
    /// 实测码率/高度（181）：同画质粗桶内按
    /// 码率比高低，旧版只比 1080/720 桶，
    /// 同桶低码率先到就抢切
    var bandwidth: Int64 = 0
    var height: Int = 0
    /// 音轨配对（198 优酷音轨不对）：master 独立
    /// 音轨组须与所选变体 AUDIO 组对上且候选
    /// 播 master 本体（拆变体单播丢音轨/错轨）；
    /// 配不上验流直接拒，发布总闸再查
    var audioPaired: Bool = true
}

/// 截流验流（同安卓 421 fail-closed）：清单
/// EXTINF 求和 / DASH 时长 / MP4 元数据时长，
/// 未知时长一律拒、<=100 秒一律拒（贴片/预告/
/// 单个分片不许当整集切进原生播放器）；master
/// 清单下钻最高码率变体验总时长
enum WebStreamVerifier {
    /// 清单相对地址绝对化（185）：分片行与
    /// URI="..." 属性按基准解析，清单型变体
    /// url 置空后引擎仍能找到分片
    static func absolutizePlaylist(
        _ text: String, base: URL
    ) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { rawLine in
                let line = String(rawLine)
                let trimmed = line.trimmingCharacters(
                    in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") {
                    if let range = line.range(of: "URI=\""),
                       let end = line[range.upperBound...]
                           .firstIndex(of: "\"") {
                        let uri = String(
                            line[range.upperBound..<end])
                        if !uri.hasPrefix("http"),
                           let abs = URL(
                               string: uri, relativeTo: base)?
                               .absoluteString {
                            return line.replacingOccurrences(
                                of: "URI=\"" + uri + "\"",
                                with: "URI=\"" + abs + "\"")
                        }
                    }
                    return line
                }
                if trimmed.hasPrefix("http") { return line }
                return URL(string: trimmed, relativeTo: base)?
                    .absoluteString ?? line
            }
            .joined(separator: "\n")
    }

    static func verify(
        url: URL?, playlistText: String,
        headers: [String: String], referer: URL
    ) async -> CapturedStreamCandidate? {
        // 爱奇艺内嵌清单文本：EXTINF 总时长验正片，
        // 变体 url 作相对分片解析基准（官方页地址）
        if playlistText.contains("#EXTM3U") {
            // 清单文本试看标记绝不切本地（桥入口
            // 查过原始文本，转义还原前再查一遍，
            // 防标记藏在转义层里漏过）
            guard !WebStreamCapture.hasTrialMarker(
                url: url, playlist: playlistText)
            else { return nil }
            // JSON 转义还原（185 爱奇艺）：清单在
            // JSON 里换行是字面 \n，不还原整表
            // 是一行注释、切本地必黑屏横跳
            let playlistText = playlistText
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\r", with: "")
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\/", with: "/")
            // 内嵌 master 清单（181）：无 EXTINF
            // 只有变体行，旧版 extinfSum=0 直接拒；
            // 下钻最高档变体清单验时长，候选直接
            // 用最高档 media 清单起播（master 作
            // 备用），不让 ABR 从低档爬
            if playlistText.contains("#EXT-X-STREAM-INF"),
               extinfSum(playlistText) <= 0 {
                guard let best = bestVariant(
                        in: playlistText,
                        base: url ?? referer),
                      let sub = await parseHLS(
                        url: best.url, headers: headers,
                        depth: 1),
                      sub.duration > 100
                else { return nil }
                let height = max(best.height, sub.height)
                let bandwidth = max(
                    best.bandwidth, sub.bandwidth)
                // 独立音轨组（198）：候选播 master
                // 清单本体（绝对化），播放器按
                // AUDIO 组配音轨；拆最高变体单播
                // 会丢音轨或拼错轨（优酷实证）。
                // 无独立音轨才拆变体直达最高档
                let audio = audioPairing(
                    in: playlistText, variant: best)
                guard audio.paired else { return nil }
                let variant = PlaybackVariant(
                    quality: WebStreamCapture.quality(
                        height: height,
                        bandwidth: bandwidth),
                    url: audio.separate ? nil : best.url,
                    backupUrls: audio.separate
                        ? []
                        : (url.map { [$0] } ?? []),
                    playlistText: audio.separate
                        ? absolutizePlaylist(
                            playlistText,
                            base: url ?? referer)
                        : nil,
                    headers: headers)
                return CapturedStreamCandidate(
                    variant: variant,
                    duration: sub.duration,
                    isManifest: true,
                    bandwidth: bandwidth, height: height,
                    audioPaired: audio.paired)
            }
            let duration = extinfSum(playlistText)
            guard duration > 100 else { return nil }
            let height = maxResolutionHeight(playlistText)
            let bandwidth = maxBandwidth(playlistText)
            let variant = PlaybackVariant(
                quality: WebStreamCapture.quality(
                    height: height, bandwidth: bandwidth),
                // url 置空（185）：清单型变体 url
                // 填官方页会被软件内核当流打开；
                // 相对分片先按基准绝对化
                url: nil,
                playlistText: absolutizePlaylist(
                    playlistText, base: url ?? referer),
                headers: headers)
            return CapturedStreamCandidate(
                variant: variant, duration: duration,
                isManifest: true,
                bandwidth: bandwidth, height: height)
        }
        guard let url,
              let kind = WebStreamCapture.kind(for: url)
        else { return nil }
        var duration = -1.0
        var height = 0
        var bandwidth: Int64 = 0
        var playURL = url
        var backupURLs: [URL] = []
        switch kind {
        case .hls:
            guard let parsed = await parseHLS(
                url: url, headers: headers, depth: 0)
            else { return nil }
            duration = parsed.duration
            height = parsed.height
            bandwidth = parsed.bandwidth
            // master 强制最高档起播（181）：候选
            // 地址换成最高码率变体 media 清单，
            // master 留作同档备用（弱网/签名过期
            // 恢复链可切回 ABR），旧版直接播
            // master，系统核 ABR 常从低档爬起
            // 独立音轨组（198）：播 master 本体
            // 让播放器配音轨，不拆变体；配不上
            // （变体 AUDIO 组无对应音轨）拒切
            guard parsed.audioPaired else { return nil }
            if !parsed.hasSeparateAudio,
               let bestURL = parsed.bestVariantURL,
               bestURL != url {
                playURL = bestURL
                backupURLs = [url]
            }
            // 独立音轨不设备用变体（198 核验）：
            // 恢复链切无音轨变体等于绕过配对
        case .dash:
            // DASH 不当候选（181）：系统内核不能
            // 播 mpd，切原生必失败再横跳回网页；
            // 留网页播放，等 HLS/MP4 候选
            return nil
        case .mp4:
            guard let probed = await probeMP4(
                url: url, headers: headers)
            else { return nil }
            duration = probed.duration
            height = probed.height
            // 无音轨 MP4 不切（198）：多半是无声
            // 分段/预览，音画不对齐留网页
            guard probed.hasAudio else { return nil }
        }
        guard duration > 100 else { return nil }
        let variant = PlaybackVariant(
            quality: WebStreamCapture.quality(
                height: height, bandwidth: bandwidth),
            url: playURL, backupUrls: backupURLs,
            headers: headers)
        return CapturedStreamCandidate(
            variant: variant, duration: duration,
            isManifest: kind != .mp4,
            bandwidth: bandwidth, height: height)
    }

    private struct Parsed {
        var duration: Double
        var height: Int
        var bandwidth: Int64
        var bestVariantURL: URL? = nil
        var hasSeparateAudio: Bool = false
        var audioPaired: Bool = true
    }

    /// 音轨配对判定（198）：扫 EXT-X-MEDIA
    /// TYPE=AUDIO 的 GROUP-ID 集合；变体带
    /// AUDIO="组" 时组必须存在才算配对；
    /// 变体无 AUDIO 但清单有独立音轨组 =
    /// 音画分离未声明配对，按配不上拒（宁留
    /// 网页不切错轨）。无音轨组 = 音画同清单
    static func audioPairing(
        in text: String,
        variant: (url: URL, bandwidth: Int64,
                  height: Int, audioGroup: String)
    ) -> (separate: Bool, paired: Bool) {
        var groups = Set<String>()
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(
                in: .whitespaces)
            guard line.hasPrefix("#EXT-X-MEDIA"),
                  line.uppercased().contains("TYPE=AUDIO")
            else { continue }
            if let group = firstText(
                pattern: "(?i)GROUP-ID=\"([^\"]+)\"",
                in: line) {
                groups.insert(group)
            }
        }
        if groups.isEmpty {
            return (separate: false, paired: true)
        }
        guard !variant.audioGroup.isEmpty,
              groups.contains(variant.audioGroup)
        else { return (separate: true, paired: false) }
        return (separate: true, paired: true)
    }

    private static func firstText(
        pattern: String, in text: String
    ) -> String? {
        guard let regex = try? NSRegularExpression(
                pattern: pattern),
              let match = regex.firstMatch(
                in: text,
                range: NSRange(
                    text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(
                match.range(at: 1), in: text)
        else { return nil }
        return String(text[range])
    }

    private static func parseHLS(
        url: URL, headers: [String: String], depth: Int
    ) async -> Parsed? {
        guard let text = await fetchText(url, headers: headers),
              text.contains("#EXTM3U"),
              // 拉回的清单/最高档变体地址带试看
              // 标记绝不切本地（桥入口只查得到
              // 原始地址，变体地址在这里才露面）
              !WebStreamCapture.hasTrialMarker(
                  url: url, playlist: text)
        else { return nil }
        var parsed = Parsed(
            duration: extinfSum(text),
            height: maxResolutionHeight(text),
            bandwidth: maxBandwidth(text))
        if depth == 0,
           text.contains("#EXT-X-STREAM-INF"),
           let best = bestVariant(in: text, base: url) {
            let audio = audioPairing(
                in: text, variant: best)
            parsed.hasSeparateAudio = audio.separate
            parsed.audioPaired = audio.paired
            parsed.bestVariantURL = best.url
            parsed.height = max(parsed.height, best.height)
            parsed.bandwidth = max(
                parsed.bandwidth, best.bandwidth)
            if parsed.duration <= 0,
               let sub = await parseHLS(
                   url: best.url, headers: headers,
                   depth: depth + 1) {
                parsed.duration = sub.duration
                parsed.height = max(
                    parsed.height, sub.height)
                parsed.bandwidth = max(
                    parsed.bandwidth, sub.bandwidth)
            }
        }
        return parsed
    }

    /// master 清单最高档变体（181）：码率优先、
    /// 同码率比分辨率高度；相对地址按清单地址
    /// 解析。无变体行返回 nil
    private static func bestVariant(
        in text: String, base: URL
    ) -> (url: URL, bandwidth: Int64, height: Int,
          audioGroup: String)? {
        var best: (bandwidth: Int64, height: Int,
                   url: URL, audioGroup: String)?
        var pendingBandwidth: Int64 = 0
        var pendingHeight = 0
        var pendingAudio = ""
        var pending = false
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(
                in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                pending = true
                pendingBandwidth = firstInt(
                    pattern: "(?i)BANDWIDTH=(\\d+)",
                    in: line) ?? 0
                pendingHeight = Int(firstInt(
                    pattern: "RESOLUTION=\\d+x(\\d+)",
                    in: line) ?? 0)
                pendingAudio = firstText(
                    pattern: "(?i)AUDIO=\"([^\"]+)\"",
                    in: line) ?? ""
                continue
            }
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            if pending,
               let resolved = URL(
                   string: line, relativeTo: base)?
                   .absoluteURL {
                let better = best == nil
                    || pendingBandwidth > best!.bandwidth
                    || (pendingBandwidth
                            == best!.bandwidth
                        && pendingHeight > best!.height)
                if better {
                    best = (pendingBandwidth,
                            pendingHeight, resolved,
                            pendingAudio)
                }
            }
            pending = false
            pendingBandwidth = 0
            pendingHeight = 0
            pendingAudio = ""
        }
        guard let best else { return nil }
        return (url: best.url,
                bandwidth: best.bandwidth,
                height: best.height,
                audioGroup: best.audioGroup)
    }

    /// MP4 元数据探针：AVURLAsset 带请求头读
    /// 时长/视频轨高度，6 秒超时按验不过处理
    /// （留网页兜底，不无限等）
    private static func probeMP4(
        url: URL, headers: [String: String]
    ) async -> (duration: Double, height: Int,
                hasAudio: Bool)? {
        var options: [String: Any] = [:]
        if !headers.isEmpty {
            // 键名即 AVURLAssetHTTPHeaderFieldsKey，
            // 该常量在 Swift 导入里不可见（引擎同口径）
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let asset = AVURLAsset(url: url, options: options)
        let work: () async
            -> (Double, Int, Bool)? = {
            do {
                let duration = try await asset.load(.duration)
                let seconds = duration.seconds
                guard seconds.isFinite, seconds > 0
                else { return nil }
                var height = 0
                var hasAudio = false
                let tracks = try await asset.load(.tracks)
                for track in tracks {
                    if track.mediaType == .audio {
                        hasAudio = true
                    }
                    guard track.mediaType == .video
                    else { continue }
                    let size = try await track.load(
                        .naturalSize)
                    height = max(
                        height, Int(abs(size.height)))
                }
                return (seconds, height, hasAudio)
            } catch {
                return nil
            }
        }
        guard let result = await withTimeout(
            seconds: 6, work: work),
            let probed = result
        else { return nil }
        return (duration: probed.0, height: probed.1,
                hasAudio: probed.2)
    }

    /// 超时竞速：先到先得，迟到结果丢弃（探针
    /// 任务本身可能继续跑完，不阻塞发布判定）
    private static func withTimeout<T>(
        seconds: Double,
        work: @escaping () async -> T
    ) async -> T? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            Task { once.resume(await work()) }
            DispatchQueue.global().asyncAfter(
                deadline: .now() + seconds
            ) {
                once.resume(nil)
            }
        }
    }

    private final class ResumeOnce<T> {
        private let lock = NSLock()
        private var continuation:
            CheckedContinuation<T?, Never>?

        init(_ continuation: CheckedContinuation<T?, Never>) {
            self.continuation = continuation
        }

        func resume(_ value: T?) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }

    private static func fetchText(
        _ url: URL, headers: [String: String]
    ) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        guard let (data, response) = try? await URLSession
            .shared.data(for: request),
            let http = response as? HTTPURLResponse,
            (200..<400).contains(http.statusCode)
        else { return nil }
        return String(
            decoding: data.prefix(2_000_000),
            as: UTF8.self)
    }

    static func extinfSum(_ text: String) -> Double {
        allMatches(
            pattern: "#EXTINF:([0-9.]+)", in: text
        ).reduce(0) { $0 + (Double($1) ?? 0) }
    }

    private static func maxResolutionHeight(
        _ text: String
    ) -> Int {
        Int(allInts(
            pattern: "RESOLUTION=\\d+x(\\d+)",
            in: text).max() ?? 0)
    }

    private static func maxBandwidth(_ text: String) -> Int64 {
        allInts(
            pattern: "(?i)BANDWIDTH=\"?(\\d+)",
            in: text).max() ?? 0
    }

    private static func allMatches(
        pattern: String, in text: String
    ) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: pattern) else { return [] }
        let range = NSRange(
            text.startIndex..., in: text)
        return regex.matches(in: text, range: range)
            .compactMap { match in
                guard match.numberOfRanges > 1,
                      let group = Range(
                          match.range(at: 1), in: text)
                else { return nil }
                return String(text[group])
            }
    }

    private static func allInts(
        pattern: String, in text: String
    ) -> [Int64] {
        allMatches(pattern: pattern, in: text)
            .compactMap { Int64($0) }
    }

    private static func firstInt(
        pattern: String, in text: String
    ) -> Int64? {
        allInts(pattern: pattern, in: text).first
    }

    /// 首个匹配的全部捕获组（无匹配组为空串）
    private static func firstMatch(
        pattern: String, in text: String
    ) -> [String]? {
        guard let regex = try? NSRegularExpression(
            pattern: pattern),
            let match = regex.firstMatch(
                in: text,
                range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (0..<match.numberOfRanges).map { index in
            guard let range = Range(
                match.range(at: index), in: text)
            else { return "" }
            return String(text[range])
        }
    }
}

/// document-start 截流 hook（每 frame，含跨域
/// iframe；JS 侧先按三家域收窄才装）：fetch/XHR
/// 只读官方已发响应抽主流（优酷 m3u8_url、腾讯
/// ul+fn+vkey 逐档配对、爱奇艺内嵌 #EXTM3U 清单
/// 文本），clone 门控只扫小文本/JSON/清单；
/// video src/MutationObserver/PerformanceObserver
/// 补漏；广告守护递归静音本 frame 全部
/// video/audio（长正片豁免、90 秒上限、事件
/// 重静音），VIP 主流无广告时哨兵不触发
enum WebStreamCaptureScript {
    /// 按当前平台生成 hook（cookie/截流隔离）：
    /// 只进本平台域 frame，别家 frame 不装 hook、
    /// 不回报流；原生桥再按账号槽位复验
    static func source(accountId: String) -> String {
        let domains = WebStreamCapture.domains(
            for: accountId)
        let list = domains.map { "'\($0)'" }
            .joined(separator: ",")
        return template.replacingOccurrences(
            of: "__PLATFORM_DOMAINS__", with: list)
    }

    private static let template = #"""
(function(){
try{
if(window.__lvguoStreamHook)return;
var host0=(location.hostname||'').toLowerCase();
var inScope=[__PLATFORM_DOMAINS__].some(function(d){
  return host0===d||host0.endsWith('.'+d);});
if(!inScope)return;
window.__lvguoStreamHook=true;
var seen={},adMuted=false,adGone=0,adStart=0,muteCool=0;
function trialHere(){
  // 试看标记只看播放器容器内文案（全页扫会
  // 被简介/评论里的「试看」误伤正片）；命中
  // 宿主按试看处理：短流不切本地、不写历史，
  // 继续等正片。只回布尔，不回页面内容
  try{
    var scopes=document.querySelectorAll(
      '[class*="player"],[class*="txp"],'+
      '[id*="player"],[class*="pay"],'+
      '[class*="vip"],[class*="trial"]');
    for(var j=0;j<scopes.length&&j<24;j++){
      var tx=(scopes[j].innerText||'').slice(0,800);
      if(/(试看|开通.{0,8}看全集|登录.{0,8}看全集|会员.{0,8}看全集)/
          .test(tx))return true;
      var cls=String(scopes[j].className||'');
      if(/trial|preview/i.test(cls))return true;
    }
  }catch(e){}
  return false;
}
function posDur(){
  var pos=0,dur=0;
  try{
    var vs=document.querySelectorAll('video');
    for(var i=0;i<vs.length;i++){
      var d=vs[i].duration;
      if(d&&isFinite(d)&&d>dur){
        dur=d;pos=vs[i].currentTime||0;}
    }
  }catch(e){}
  return {pos:pos,dur:dur,trial:trialHere()};
}
function hashText(t){
  var h=5381;
  for(var i=0;i<t.length;i++){
    h=((h<<5)+h+t.charCodeAt(i))|0;
  }
  return h;
}
function report(url,playlist){
  try{
    // 去重键带内容哈希（181）：旧键只看清单
    // 长度，同长不同档/不同集清单被误吞
    var key=(url||'')+'|'+(playlist
      ?playlist.length+':'+hashText(playlist):0);
    // 202 同址清单长大可重报：30 秒内去重，
    // 过后重报给宿主重验整集主流（优酷分段
    // 清单同址推进，旧版一址只报一次）
    var nowMs=Date.now();
    if(seen[key]&&nowMs-seen[key]<30000)return;
    seen[key]=nowMs;
    var pd=posDur();
    window.webkit.messageHandlers.lvguoStream.postMessage(
      {url:url||'',playlist:playlist||'',
       base:String(location.href||'').slice(0,512),
       pos:pd.pos,dur:pd.dur,trial:!!pd.trial});
  }catch(e){}
}
function clean(t){
  return String(t||'').replace(/\\n/g,'\n')
    .replace(/\\r/g,'').replace(/\\t/g,' ')
    .replace(/\\"/g,'"').replace(/\\\//g,'/')
    .replace(/\\u0026/g,'&').replace(/&amp;/g,'&');
}
function scan(raw){
  try{
    if(!raw||typeof raw!=='string')return;
    var t=clean(raw.length>3000000?raw.slice(0,3000000):raw);
    var mi=t.indexOf('#EXTM3U');
    if(mi>=0){
      var end=t.indexOf('#EXT-X-ENDLIST',mi);
      var pl=end>mi?t.slice(mi,end+15):t.slice(mi,mi+600000);
      if(pl.indexOf('#EXTINF')>=0)report('',pl);
    }
    var re=/https?:\/\/[^\s"'<>\\]+/g,m,count=0;
    while((m=re.exec(t))&&count<80){
      var u=m[0].replace(/[),.;]+$/,'');
      var low=u.toLowerCase(),path=low.split('?')[0];
      // DASH 不报（181）：系统内核不能播 mpd，
      // 当候选切原生只会失败再回网页横跳；
      // 留网页等 HLS/MP4 候选
      if(path.indexOf('.m3u8')>=0||
        path.indexOf('.mp4')>=0||
        /\/m3u8(\/|$)/.test(path)){
        if(low.indexOf('/ad/')<0&&low.indexOf('/ads/')<0&&
           low.indexOf('advert')<0){
          report(u,'');count++;
        }
      }
    }
    // 腾讯 getvinfo 配对（181）：优先同对象内
    // ul+fn+vkey 配对（按 },{ 切对象段逐段找），
    // 三组独立正则同序配对在别处也出现 ul/fn
    // 时会错位拼出假流；对象内配不到且三组数
    // 量严格相等时才退同序配对，数量不等宁可
    // 不拼（留网页，不拿错流切原生）
    var paired=0;
    var chunks=t.split(/\}\s*,\s*\{/);
    for(var ci=0;ci<chunks.length&&paired<16;ci++){
      var seg=chunks[ci];
      if(seg.length>4000)continue;
      var mu=/"ul"\s*:\s*"([^"]+)"/.exec(seg);
      var mf=/"fn"\s*:\s*"([^"]+\.(?:mp4|m3u8))"/
        .exec(seg);
      if(!mu||!mf)continue;
      var mv=/"(?:vkey|fvkey)"\s*:\s*"([^"]+)"/
        .exec(seg);
      var joined0=clean(mu[1]).replace(/\/?$/,'/')+
        clean(mf[1]).replace(/^\//,'');
      if(mv)joined0+=(joined0.indexOf('?')>=0
        ?'&':'?')+'vkey='+clean(mv[1]);
      if(/^https?:\/\//i.test(joined0)){
        report(joined0,'');paired++;}
    }
    if(!paired){
      var uls=[],fns=[],vks=[],mm;
      var reUl=/"ul"\s*:\s*"([^"]+)"/g;
      while((mm=reUl.exec(t))&&uls.length<16)
        uls.push(mm[1]);
      var reFn=/"fn"\s*:\s*"([^"]+\.(?:mp4|m3u8))"/g;
      while((mm=reFn.exec(t))&&fns.length<16)
        fns.push(mm[1]);
      var reVk=/"(?:vkey|fvkey)"\s*:\s*"([^"]+)"/g;
      while((mm=reVk.exec(t))&&vks.length<16)
        vks.push(mm[1]);
      if(uls.length&&uls.length===fns.length
         &&(!vks.length||vks.length===fns.length)){
        for(var ti=0;ti<uls.length;ti++){
          var base=clean(uls[ti]),file=clean(fns[ti]);
          var joined=base.replace(/\/?$/,'/')+
            file.replace(/^\//,'');
          if(vks[ti])joined+=
            (joined.indexOf('?')>=0?'&':'?')+
            'vkey='+clean(vks[ti]);
          if(/^https?:\/\//i.test(joined))
            report(joined,'');
        }
      }
    }
  }catch(e){}
}
function relevant(u){
  var low=String(u||'').toLowerCase();
  // 分片/图片大响应不 clone 扫描，防拖垮播放与内存
  if(/\.(ts|m4s|m4a|aac|jpg|jpeg|png|webp|gif|woff2?)(\?|$)/.test(low))return false;
  return /getvinfo|dash|ups|playlist|m3u8|vod|play|video|stream/.test(low);
}
try{
  var origFetch=window.fetch;
  if(origFetch){
    window.fetch=function(){
      var args=arguments;
      var url=args[0]&&(args[0].url||args[0]);
      var pr=origFetch.apply(this,args);
      try{
        if(relevant(url)&&pr&&pr.then){
          pr.then(function(resp){
            try{
              var ct=(resp.headers&&resp.headers.get(
                'content-type'))||'';
              var cl=parseInt((resp.headers&&resp.headers.get(
                'content-length'))||'0',10);
              // 只 clone 小文本/JSON/清单，分片与大响应跳过
              if(cl>3000000)return;
              if(/video\/|audio\/|octet-stream|mp2t|image\//.test(ct))return;
              if(/json|text|mpegurl|dash/.test(ct)||relevant(url)){
                resp.clone().text().then(scan).catch(function(){});
              }
            }catch(e){}
          }).catch(function(){});
        }
      }catch(e){}
      return pr;
    };
  }
}catch(e){}
try{
  var XO=XMLHttpRequest.prototype.open;
  var XS=XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open=function(m,u){
    this.__lvguoUrl=u;return XO.apply(this,arguments);
  };
  XMLHttpRequest.prototype.send=function(){
    try{
      var xhr=this;
      xhr.addEventListener('load',function(){
        try{
          if(!relevant(xhr.__lvguoUrl))return;
          if(!xhr.responseType||xhr.responseType==='text'){
            scan(xhr.responseText);
          }else if(xhr.responseType==='json'&&xhr.response){
            try{scan(JSON.stringify(xhr.response));}catch(e){}
          }
        }catch(e){}
      });
    }catch(e){}
    return XS.apply(this,arguments);
  };
}catch(e){}
function scanVideoSrc(v){
  try{
    var src=v&&(v.currentSrc||v.src);
    if(src&&/^https?:\/\//i.test(src))scan(src);
    if(v){
      var ss=v.querySelectorAll('source');
      for(var i=0;i<ss.length;i++){
        if(ss[i].src)scan(ss[i].src);
      }
    }
  }catch(e){}
}
function bindVideo(v){
  try{
    if(!v||v.__lvguoSrcBound)return;
    v.__lvguoSrcBound=true;
    scanVideoSrc(v);
    ['loadedmetadata','playing','loadstart'].forEach(
      function(ev){
        v.addEventListener(ev,function(){
          scanVideoSrc(v);});
      });
  }catch(e){}
}
try{
  var bindAll=function(){
    document.querySelectorAll('video').forEach(bindVideo);
  };
  bindAll();
  document.addEventListener('DOMContentLoaded',bindAll);
  var mo=new MutationObserver(function(muts){
    for(var i=0;i<muts.length;i++){
      var mu=muts[i];
      if(mu.type==='attributes'&&mu.target){
        if(mu.target.tagName==='VIDEO')
          scanVideoSrc(mu.target);
        else if(mu.target.tagName==='SOURCE'&&
                mu.target.src)scan(mu.target.src);
      }
      if(mu.addedNodes){
        mu.addedNodes.forEach(function(n){
          if(!n||n.nodeType!==1)return;
          if(n.tagName==='VIDEO')bindVideo(n);
          if(n.querySelectorAll)
            n.querySelectorAll('video').forEach(bindVideo);
        });
      }
    }
  });
  mo.observe(document.documentElement,
    {childList:true,subtree:true,attributes:true,
     attributeFilter:['src']});
}catch(e){}
try{
  if(window.PerformanceObserver){
    var po=new PerformanceObserver(function(list){
      var es=list.getEntries();
      for(var i=0;i<es.length;i++)scan(es[i].name);
    });
    po.observe({entryTypes:['resource']});
    try{
      performance.getEntriesByType('resource')
        .forEach(function(e){scan(e.name);});
    }catch(e){}
  }
}catch(e){}
function adHere(){
  try{
    var els=document.querySelectorAll(
      '[class*="txp_ad"],[class*="ad-container"],'+
      '[class*="preroll"],[class*="iqp-ad"],'+
      '[class*="player-ad"],[class*="video-ad"]');
    var adVis=false;
    for(var i=0;i<els.length;i++){
      var r=els[i].getBoundingClientRect();
      if(r.width>40&&r.height>20){adVis=true;break;}
    }
    // 倒计时文案只看播放器/ad 容器内文本
    // （181）：旧版扫全页 innerText，评论/简介
    // 里出现「剩余x秒」就误判广告静音正片，
    // 且每 300ms 全页取文本拖帧
    var scopes=document.querySelectorAll(
      '[class*="player"],[class*="txp"],'+
      '[class*="ad"],[id*="player"]');
    for(var j=0;j<scopes.length&&j<24;j++){
      var tx=(scopes[j].innerText||'').slice(0,600);
      if(/(跳过广告|广告剩余|剩余\s*\d+\s*秒后|秒后跳过|广告\s*\d+\s*秒)/
          .test(tx))return 2;
    }
    if(adVis)return 1;
  }catch(e){}
  return 0;
}
function inAdContainer(el){
  var n=el;
  for(var i=0;i<6&&n;i++){
    var cls=String(n.className||'');
    if(/txp_ad|ad-container|preroll|iqp-ad|player-ad|video-ad/
        .test(cls))return true;
    n=n.parentElement;
  }
  return false;
}
function muteOne(el,m,level){
  // 只静音疑似广告元素（181）：长正片
  // （>300 秒）任何等级都不静音；未知时长只
  // 静音 ad 容器内或小面积元素，全页扫静音
  // 会把正片/背景音一起掐掉
  var dur=el.duration;
  if(m){
    if(dur&&isFinite(dur)&&dur>300)return;
    // 201 优酷无声主因：旧版 knownShort
    // （分段时长<=300）绕过 ad 容器/面积
    // 检查，全屏大画面正片只要 adHere 误判
    // 就被 muted+volume=0，且 volumechange
    // 重静音锁死音量（音量键无反应、进系统
    // 播放器声音调不了）。只静音 ad 容器内
    // 元素；level1（只有残留容器可见）不静
    // 音大面积元素。真广告元素本就在容器内
    if(!inAdContainer(el))return;
    if(level<2){
      var r0=el.getBoundingClientRect
        ?el.getBoundingClientRect():null;
      if(r0&&r0.width*r0.height>200000)return;
    }
    if(el.__lvguoPrevMuted===undefined){
      // 宿主静音起播的元素 prev 按未静音记，
      // 广告结束恢复不回落永久静音（201）
      el.__lvguoPrevMuted=el.__lvguoAutoMuted
        ?false:el.muted;
      el.__lvguoPrevVol=el.volume>0?el.volume:1;
    }
    // 只动 muted 不动 volume（201）：少一个
    // 状态维度，恢复/用户调音量不被 volume=0
    // 乘法掐死
    el.muted=true;
    if(!el.__lvguoMuteBound){
      el.__lvguoMuteBound=true;
      var remute=function(){
        if(adMuted&&!(this.duration>300)
           &&inAdContainer(this)){
          this.muted=true;}
      };
      el.addEventListener('play',remute);
      el.addEventListener('playing',remute);
      // 不绑 volumechange 重静音（201）：
      // 用户/系统播放器开声调音量要让行，
      // 旧版开声动作被反手掐掉
    }
  }else{
    // 恢复静音前原状态（181）：旧版一律
    // volume=1，用户原本小音量/静音被冲掉
    if(el.__lvguoPrevMuted!==undefined){
      el.muted=el.__lvguoPrevMuted;
      if(el.__lvguoPrevVol>0)
        el.volume=el.__lvguoPrevVol;
      else if(el.volume===0)el.volume=1;
      el.__lvguoPrevMuted=undefined;
      el.__lvguoPrevVol=undefined;
    }
  }
}
function muteFrame(m,level){
  try{
    var vs=document.querySelectorAll('video,audio');
    for(var i=0;i<vs.length;i++)muteOne(vs[i],m,level);
    var fr=document.querySelectorAll('iframe');
    for(var j=0;j<fr.length;j++){
      try{
        var fd=fr[j].contentDocument;
        if(fd){
          var fvs=fd.querySelectorAll('video,audio');
          for(var k=0;k<fvs.length;k++)
            muteOne(fvs[k],m,level);
        }
      }catch(e){}
    }
  }catch(e){}
}
// 跨 frame 停声（181）：宿主关页/切原生时向
// 各 frame postMessage，本 frame 收到即停全部
// 媒体并转发子 frame，防 iframe 双声残留
try{
  window.addEventListener('message',function(e){
    if(e.data!=='lvguoStopMedia')return;
    try{
      document.querySelectorAll('video,audio')
        .forEach(function(v){
          try{v.pause();v.muted=true;}catch(err){}
        });
      document.querySelectorAll('iframe')
        .forEach(function(fr){
          try{fr.contentWindow.postMessage(
            'lvguoStopMedia','*');}catch(err){}
        });
    }catch(err){}
  });
}catch(e){}
// 202 周期重扫主流（15 秒）：官方取流响应
// 可能赶在 hook 装好前发出、或同址清单随分段
// 长大，靠 video src 与资源表重报（report 内
// 30 秒去重，宿主验流封顶，不刷官方）
setInterval(function(){
  try{
    document.querySelectorAll('video')
      .forEach(scanVideoSrc);
    if(window.performance&&
       performance.getEntriesByType){
      performance.getEntriesByType('resource')
        .forEach(function(e){scan(e.name);});
    }
  }catch(e){}
},15000);
var lastTimePos=-1;
setInterval(function(){
  try{
    // 正片进度回报（切原生续播点）：只报长时长，
    // 广告短进度不污染；2 秒一报、位置没变不报
    var pd=posDur();
    if(pd.dur>100&&Math.abs(pd.pos-lastTimePos)>1){
      lastTimePos=pd.pos;
      window.webkit.messageHandlers.lvguoStream.postMessage(
        {event:'time',pos:pd.pos,dur:pd.dur,
         trial:!!pd.trial,
         base:String(location.href||'').slice(0,512)});
    }
  }catch(e){}
},2000);
setInterval(function(){
  try{
    var lv=adHere(),now=Date.now();
    if(lv&&now>=muteCool){
      if(!adMuted){adMuted=true;adStart=now;}
      // 静音上限 90 秒：误判/广告容器常驻不永久静音，
      // 到上限放声并冷却 60 秒再判
      if(now-adStart>90000){
        adMuted=false;muteCool=now+60000;muteFrame(false);
        return;
      }
      adGone=0;muteFrame(true,lv);
    }else if(adMuted){
      adGone++;
      muteFrame(true,2);
      if(adGone>=4){adMuted=false;muteFrame(false);}
    }
  }catch(e){}
},300);
}catch(e){}
})();
"""#
}

/// 网页进度/开播回报脚本（181）：每 frame 装，
/// 与截流 hook 独立——无 hints/需重登/非三平台
/// 网页播放也要有 playing 信号给卡死看守、进
/// 度给历史回写。只报位置/时长/事件名，不读
/// 页面内容；5 秒节流，暂停/结束/离页补报
enum WebProgressScript {
    static let source = #"""
(function(){
try{
if(window.__lvguoProgressHook)return;
window.__lvguoProgressHook=true;
var lastSent=0,lastPos=-1,playingSent=false;
var wantRate=0;
function bestVideo(){
  var vs=document.querySelectorAll('video');
  var best=null,bestDur=0;
  for(var i=0;i<vs.length;i++){
    var d=vs[i].duration;
    if(d&&isFinite(d)&&d>bestDur){
      bestDur=d;best=vs[i];}
  }
  return best;
}
function trialHere(){
  try{
    var scopes=document.querySelectorAll(
      '[class*="player"],[class*="txp"],'+
      '[id*="player"],[class*="pay"],'+
      '[class*="vip"],[class*="trial"]');
    for(var j=0;j<scopes.length&&j<24;j++){
      var tx=(scopes[j].innerText||'').slice(0,800);
      if(/(试看|开通.{0,8}看全集|登录.{0,8}看全集|会员.{0,8}看全集)/
          .test(tx))return true;
      if(/trial|preview/i.test(
          String(scopes[j].className||'')))
        return true;
    }
  }catch(e){}
  return false;
}
function send(event,force){
  try{
    var v=bestVideo();
    if(!v)return;
    var now=Date.now();
    if(!force&&now-lastSent<5000
       &&Math.abs((v.currentTime||0)-lastPos)<4)
      return;
    if(wantRate&&v.playbackRate!==wantRate){
      try{v.playbackRate=wantRate;}catch(e){}}
    lastSent=now;lastPos=v.currentTime||0;
    window.webkit.messageHandlers.lvguoProgress
      .postMessage({event:event,
        pos:v.currentTime||0,dur:v.duration||0,
        paused:!!v.paused,rate:v.playbackRate||1,
        trial:trialHere()});
  }catch(e){}
}
document.addEventListener('playing',function(){
  if(!playingSent){
    playingSent=true;send('playing',true);
  }else{send('time',false);}
},true);
document.addEventListener('timeupdate',function(){
  send('time',false);
},true);
document.addEventListener('pause',function(){
  send('pause',true);
},true);
document.addEventListener('ended',function(){
  send('ended',true);
},true);
document.addEventListener('visibilitychange',
  function(){
    if(document.visibilityState==='hidden')
      send('pause',true);
  });
window.addEventListener('pagehide',function(){
  send('pause',true);
});
try{
  window.addEventListener('message',function(e){
    // 宿主控件通道（203 优酷快进等正常操作
    // 没有）：官方控件被 hints 藏掉、截流切
    // 不进原生时宿主底栏驱动页内 video。
    // 只认本脚本的 lvguoCtl: 前缀，短广告
    // video（时长<=60）不接管，无正片 video
    // 的 frame 转发子 frame
    if(typeof e.data==='string'
       &&e.data.indexOf('lvguoCtl:')===0){
      try{
        var parts=e.data.split(':');
        var cmd=parts[1]||'';
        var arg=parseFloat(parts[2]||'0');
        var v=bestVideo();
        var dur=v&&isFinite(v.duration)
          ?v.duration:0;
        if(!v||(dur>0&&dur<=60)){
          document.querySelectorAll('iframe')
            .forEach(function(fr){
              try{fr.contentWindow.postMessage(
                e.data,'*');}catch(err){}
            });
          return;
        }
        if(cmd==='toggle'){
          if(v.paused){
            window.__lvguoUserPaused=false;
            try{window.parent.postMessage(
              'lvguoUserPaused:0','*');}catch(err){}
            var p=v.play();
            if(p&&p.catch)p.catch(function(){});}
          else{
            window.__lvguoUserPaused=true;
            try{window.parent.postMessage(
              'lvguoUserPaused:1','*');}catch(err){}
            v.pause();}
        }else if(cmd==='seekBy'&&isFinite(arg)){
          var t=(v.currentTime||0)+arg;
          if(t<0)t=0;
          if(dur>0&&t>dur-0.5)t=dur-0.5;
          v.currentTime=t;
        }else if(cmd==='seekFrac'
                 &&isFinite(arg)&&dur>0){
          var f=Math.min(1,Math.max(0,arg));
          v.currentTime=Math.min(
            dur-0.5,Math.max(0,f*dur));
        }else if(cmd==='rate'&&isFinite(arg)
                 &&arg>=0.25&&arg<=4){
          wantRate=arg;v.playbackRate=arg;
        }else{return;}
        send('time',true);
        setTimeout(function(){
          send('time',true);},350);
      }catch(err){}
      return;
    }
    if(e.data!=='lvguoStopMedia')return;
    try{
      document.querySelectorAll('video,audio')
        .forEach(function(v){
          try{v.pause();v.muted=true;}catch(err){}
        });
      document.querySelectorAll('iframe')
        .forEach(function(fr){
          try{fr.contentWindow.postMessage(
            'lvguoStopMedia','*');}catch(err){}
        });
    }catch(err){}
  });
}catch(e){}
}catch(e){}
})();
"""#
}

/// preloadUrls 预连接：只对 origin 做 TLS 握手预热
/// （暖 DNS/路由），不发 HTTP、不带 cookie、不打
/// 业务接口；WKWebView 不复用这条连接，收益以
/// DNS 缓存为主，失败静默
enum WebPreconnect {
    private static let lock = NSLock()
    private static var active: [String: NWConnection] = [:]
    private static var warmedAt: [String: Date] = [:]

    static func warm(urls: [String]) {
        for raw in urls.prefix(3) {
            guard let url = URL(string: raw),
                  url.scheme?.lowercased() == "https",
                  let host = url.host, !host.isEmpty
            else { continue }
            let key = host.lowercased()
            let connection = NWConnection(
                host: NWEndpoint.Host(host),
                port: 443, using: .tls)
            // 原子占位 + 90 秒去重：每集重做 TLS
            // 握手观感接近探活，不做
            lock.lock()
            let fresh = warmedAt[key].map {
                Date().timeIntervalSince($0) < 90
            } ?? false
            if active[key] != nil || fresh {
                lock.unlock()
                continue
            }
            active[key] = connection
            warmedAt[key] = Date()
            lock.unlock()
            let queue = DispatchQueue.global(
                qos: .utility)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready, .failed, .cancelled:
                    connection.cancel()
                    WebPreconnect.lock.lock()
                    WebPreconnect.active[key] = nil
                    WebPreconnect.lock.unlock()
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 3) {
                connection.cancel()
            }
        }
    }
}

/// 内嵌网页无感播放页：全屏官方播放页（与登录共
/// 用模块持久化 cookie 库），自动播放、页面试图
/// 拉起官方 App 的深链一律拦下留在页内；顶部只
/// 留关闭/标题/刷新/官方 App 兜底，播放控件用
/// 官方页自己的（画质/选集/弹幕都在页内）
struct WebPlaybackView: View {
    let target: WebPlaybackTarget
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var errorText: String?
    @State private var reloadToken = 0
    /// nativeHints 时顶部栏自动隐藏（只剩视频
    /// 画面），点顶部唤出；无 hints/需重登常显
    @State private var showChrome = true
    @State private var chromeToken = 0
    @State private var toast: String?
    @State private var toastToken = 0
    /// 宿主播放控件（203 优酷快进等正常操作
    /// 没有）：官方控件被 hints 藏掉、截流切
    /// 不进原生时底栏驱动页内 video，暂停/
    /// 快进退/拖进度/倍速齐全；状态由进度
    /// 脚本回报，命令经 postMessage 到各 frame
    @State private var showControls = false
    @State private var controlsToken = 0
    @State private var webPos = 0.0
    @State private var webDur = 0.0
    @State private var webPaused = false
    @State private var webRate = 1.0
    @State private var scrubbing = false
    @State private var scrubFrac = 0.0
    @State private var controlToken = 0
    @State private var controlCommand = ""

    init(target: WebPlaybackTarget) {
        self.target = target
        // 有 hints/无边框的网页播放进页即只剩画面：
        // 顶栏初始就藏（顶部小把手可唤出关闭/刷新），
        // 不摆加载提示、不等开播才撤栏（178）
        _showChrome = State(initialValue:
            target.needsRelogin
                || (target.effectiveHints == nil
                    && !target.borderless))
    }

    private var autoHideChrome: Bool {
        // 需重登顶栏常显（181）：关闭/刷新/官方
        // App 出口不能藏，登录页也不是纯画面
        !target.needsRelogin
            && (target.effectiveHints != nil
                || target.borderless)
    }
    // 网页播放一律横屏：竖屏 16:9 只能是中间
    // 一条+上下大黑边，横屏才铺满；失效也一样
    private var wantsLandscape: Bool { autoHideChrome }

    private func showToast(_ text: String) {
        toastToken += 1
        let token = toastToken
        withAnimation(.easeInOut(duration: 0.2)) {
            toast = text
        }
        Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 2_200_000_000)
            if token == toastToken {
                withAnimation(.easeInOut(duration: 0.2)) {
                    toast = nil
                }
            }
        }
    }

    private func scheduleChromeHide() {
        guard autoHideChrome else { return }
        chromeToken += 1
        let token = chromeToken
        Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 4_000_000_000)
            if token == chromeToken {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showChrome = false
                }
            }
        }
    }

    private func scheduleControlsHide() {
        controlsToken += 1
        let token = controlsToken
        Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: 4_000_000_000)
            guard token == controlsToken else {
                return
            }
            // 暂停/拖动中不藏控件，用户正操作
            if webPaused || scrubbing {
                scheduleControlsHide()
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = false
            }
        }
    }

    private func sendControl(_ command: String) {
        controlCommand = command
        controlToken += 1
        scheduleControlsHide()
    }

    private func formatWebTime(_ seconds: Double)
        -> String {
        let total = max(0, Int(seconds.rounded()))
        if total >= 3600 {
            return String(
                format: "%d:%02d:%02d",
                total / 3600, (total % 3600) / 60,
                total % 60)
        }
        return String(
            format: "%d:%02d", total / 60, total % 60)
    }

    @ViewBuilder
    private var webControlsBar: some View {
          // 宿主底栏控件（203）：暂停/快退快进
          // 15 秒/拖进度/倍速，驱动页内 video；
          // 时长是页内可 seek 范围（优酷分段时
          // 为分段时长，整集靠官方续播下一段）
          if webDur > 0 {
            VStack {
                Spacer()
                if showControls {
                    HStack(spacing: 14) {
                        Button {
                            webPaused.toggle()
                            sendControl("toggle")
                        } label: {
                            Image(systemName: webPaused
                                  ? "play.fill"
                                  : "pause.fill")
                                .font(.system(
                                    size: 18,
                                    weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44,
                                       height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            webPaused ? "播放" : "暂停")
                        Button {
                            webPos = max(0, webPos - 15)
                            sendControl("seekBy:-15")
                        } label: {
                            Image(systemName:
                                  "gobackward.15")
                                .font(.system(size: 20))
                                .foregroundStyle(.white)
                                .frame(width: 44,
                                       height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("快退15秒")
                        Button {
                            webPos = min(
                                webDur, webPos + 15)
                            sendControl("seekBy:15")
                        } label: {
                            Image(systemName:
                                  "goforward.15")
                                .font(.system(size: 20))
                                .foregroundStyle(.white)
                                .frame(width: 44,
                                       height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("快进15秒")
                        Text(formatWebTime(
                            scrubbing
                                ? scrubFrac * webDur
                                : webPos))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white)
                        Slider(
                            value: Binding(
                                get: {
                                    scrubbing
                                        ? scrubFrac
                                        : (webDur > 0
                                           ? min(1, max(
                                               0, webPos
                                                   / webDur))
                                           : 0)
                                },
                                set: { scrubFrac = $0 }),
                            in: 0...1
                        ) { editing in
                            if editing {
                                scrubbing = true
                                scrubFrac = webDur > 0
                                    ? min(1, max(
                                        0, webPos / webDur))
                                    : 0
                            } else {
                                scrubbing = false
                                webPos = scrubFrac * webDur
                                sendControl(
                                    "seekFrac:\(scrubFrac)")
                            }
                        }
                        .tint(.white)
                        Text(formatWebTime(webDur))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(
                                .white.opacity(0.7))
                        Button {
                            let rates = [1.0, 1.25, 1.5,
                                         2.0, 0.5]
                            let idx = rates.firstIndex(
                                where: {
                                    abs($0 - webRate)
                                        < 0.01
                                }) ?? 0
                            let next = rates[
                                (idx + 1) % rates.count]
                            webRate = next
                            sendControl("rate:\(next)")
                        } label: {
                            Text(webRate == 1
                                 ? "倍速"
                                 : String(
                                     format: "%.2gx",
                                     webRate))
                                .font(.subheadline
                                    .weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(minWidth: 44,
                                       minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("倍速")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 18)
                    .padding(.bottom, 10)
                    .background(
                        LinearGradient(
                            colors: [
                                .black.opacity(0),
                                .black.opacity(0.72)],
                            startPoint: .top,
                            endPoint: .bottom))
                } else {
                    Button {
                        withAnimation(
                            .easeInOut(duration: 0.25)
                        ) { showControls = true }
                        scheduleControlsHide()
                    } label: {
                        Capsule()
                            .fill(Color.white.opacity(0.35))
                            .frame(width: 44, height: 5)
                            .frame(width: 180, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("显示播放控件")
                }
            }
          }
    }

    private func requestOrientation(
        _ mask: UIInterfaceOrientationMask
    ) {
        guard let scene = UIApplication.shared
            .connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: {
                $0.activationState == .foregroundActive
            })
            ?? UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first
        else { return }
        scene.requestGeometryUpdate(
            UIWindowScene.GeometryPreferences.iOS(
                interfaceOrientations: mask)) { _ in }
    }

    var body: some View {
        // 顶栏悬浮 overlay，不挤压网页画面；
        // 网页始终全屏，栏显隐不引起页面重排
        ZStack(alignment: .top) {
            ZStack {
                WebPlaybackWebView(
                    target: target,
                    reloadToken: reloadToken,
                    controlToken: controlToken,
                    controlCommand: controlCommand,
                    onLoading: { loading = $0 },
                    onError: { errorText = $0 },
                    onControlState: { pos, dur, paused, rate in
                        if !scrubbing { webPos = pos }
                        if dur > 0 { webDur = dur }
                        webPaused = paused
                        if rate > 0 { webRate = rate }
                    },
                    // 加载过程不摆提示（178）：拦深链、
                    // 切原页、加载慢都只记日记，画面
                    // 自己说话，不弹胶囊打扰
                    onBlockedScheme: {},
                    onFallback: {},
                    onPlaying: {
                        // 真开始播才撤转圈+藏顶栏
                        // （同安卓 390），只剩画面；
                        // 宿主底栏先亮 4 秒让用户知道
                        // 快进/暂停在哪（203）
                        loading = false
                        errorText = nil
                        if autoHideChrome {
                            withAnimation(
                                .easeInOut(duration: 0.25)
                            ) { showChrome = false }
                        }
                        withAnimation(
                            .easeInOut(duration: 0.25)
                        ) { showControls = true }
                        scheduleControlsHide()
                    },
                    // 卡住给出口（181）：旧版 onStalled
                    // 是空闭包，16 秒未播只记日记，
                    // 用户对着黑屏无路可走；现唤出顶
                    // 栏（关闭/刷新/官方 App）+ 轻提示
                    onStalled: {
                        loading = false
                        withAnimation(
                            .easeInOut(duration: 0.25)
                        ) { showChrome = true }
                        showToast(
                            "加载较慢，可刷新或打开官方 App")
                        // 顶栏不自动藏：播起来 onPlaying
                        // 会藏，卡住时出口一直留着
                    })
                // 不摆加载转圈（178）：黑底等画面，
                // 官方页出画即播；真失败才摆重试
                if let errorText {
                    VStack(spacing: 12) {
                        Text("播放页加载失败")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                        HStack(spacing: 12) {
                            Button("重试") {
                                self.errorText = nil
                                loading = true
                                reloadToken += 1
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 9)
                            .background(
                                Color.accentColor,
                                in: Capsule())
                            .buttonStyle(.plain)
                            // 继续等待（181）：慢网误判
                            // 时不强迫刷新，撤掉提示让
                            // 页面自己播出来
                            Button("继续等待") {
                                self.errorText = nil
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 9)
                            .background(
                                Color.white.opacity(0.15),
                                in: Capsule())
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(24)
                    // 官方错误页常是白底，白字提示
                    // 必须自带深色底才看得见（181）
                    .background(
                        Color.black.opacity(0.82),
                        in: RoundedRectangle(
                            cornerRadius: 20))
                    .padding(.horizontal, 24)
                }
            }
          if showChrome {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(
                            Color.white.opacity(0.12),
                            in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
                VStack(alignment: .leading, spacing: 1) {
                    Text(target.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if !target.platform.isEmpty {
                        Text(target.platform)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    errorText = nil
                    loading = true
                    reloadToken += 1
                    scheduleChromeHide()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(
                            Color.white.opacity(0.12),
                            in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新")
                if let app = target.appURL {
                    Button("官方App") {
                        scheduleChromeHide()
                        Task { @MainActor in
                            let opened = await UIApplication
                                .shared.open(app)
                            if !opened {
                                showToast(
                                    "未检测到官方 App，继续页内播放")
                            }
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.accentColor, in: Capsule())
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(
                LinearGradient(
                    colors: [.black.opacity(0.72),
                             .black.opacity(0)],
                    startPoint: .top, endPoint: .bottom))
            // 栏内任何点按续期自动隐藏计时
            .simultaneousGesture(
                TapGesture().onEnded {
                    scheduleChromeHide()
                })
          } else {
            // 常驻小把手唤出顶栏：只占顶部中央一小
            // 块，不再整条透明区盖住网页顶部控件
            Button {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showChrome = true
                    showControls = true
                }
                scheduleChromeHide()
                scheduleControlsHide()
            } label: {
                Capsule()
                    .fill(Color.white.opacity(0.35))
                    .frame(width: 44, height: 5)
                    .frame(width: 180, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("显示工具栏")
          }
          if webDur > 0 {
            webControlsBar
          }
        }
        .background(Color.black)
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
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
        // 左边缘右滑关闭（与网页手势配合见
        // EdgeSwipeBack：不吞点按、跟随反馈）
        .coverSwipeBack()
        .onAppear {
            if target.needsRelogin {
                showToast("登录已失效，画质受限，请在资源页重新登录")
            }
            UIApplication.shared.isIdleTimerDisabled = true
            scheduleChromeHide()
            if wantsLandscape {
                requestOrientation(.landscape)
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if wantsLandscape {
                requestOrientation(.portrait)
            }
        }
    }
}

private struct WebPlaybackWebView: UIViewRepresentable {
    let target: WebPlaybackTarget
    let reloadToken: Int
    var controlToken: Int = 0
    var controlCommand: String = ""
    let onLoading: (Bool) -> Void
    let onError: (String?) -> Void
    var onControlState:
        (Double, Double, Bool, Double) -> Void =
            { _, _, _, _ in }
    var onBlockedScheme: () -> Void = {}
    var onFallback: () -> Void = {}
    var onPlaying: () -> Void = {}
    var onStalled: () -> Void = {}

    var effectiveHints: WebNativeHints? {
        target.effectiveHints
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(
            onLoading: onLoading, onError: onError)
        coordinator.onBlockedScheme = onBlockedScheme
        coordinator.onFallback = onFallback
        coordinator.onPlaying = onPlaying
        coordinator.onStalled = onStalled
        coordinator.onControlState = onControlState
        coordinator.target = target
        coordinator.fallbackURL = target.fallbackURL
        coordinator.route = target.route
        coordinator.needsRelogin = target.needsRelogin
        return coordinator
    }

    func makeUIView(context: Context) -> WKWebView {
        // 201 优酷无声音量键无反应：网页播放从
        // 未激活音频会话（启动只配 category，
        // 激活只在原生播放器路径），直达继续播
        // 放时会话未激活、音量键无反应。进网页
        // 播放先激活 .playback 会话
        PlaybackEngine.configureAudioSession()
        let configuration = WKWebViewConfiguration()
        // 与登录页同一个模块持久化库：已登录状态
        // 直接带进播放页
        configuration.websiteDataStore =
            ModuleWebDataStore.store(for: target.moduleId)
        // 系统原生播放器体验：有 hints 的爱优腾
        // 网页播放不走页内小窗，一播即进 iOS
        // 原生全屏播放器；无 hints 旧源页内播放。
        // 截流开启/需重登必须允许 inline（181）：
        // 截流靠延迟全屏留约 10 秒窗口切原生，
        // 禁 inline 时一播就被系统全屏播放器接
        // 管，窗口与网页控件全没了；需重登页内
        // 登录也不能被全屏播放器盖住
        configuration.allowsInlineMediaPlayback =
            effectiveHints == nil
            || target.captureEnabled
            || target.needsRelogin
            // 204 优酷留页内播，宿主底栏控件才
            // 在场；禁 inline 会被系统全屏接管
            || target.accountId == "youku"
        configuration.allowsPictureInPictureMediaPlayback = true
        // 无感自动播放：不要求用户手势才出声出画
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let hints = effectiveHints
        context.coordinator.hasNativeHints = hints != nil
        if let hints {
            // nativeHints：documentStart 注入藏边框/
            // 最高清/全屏脚本，只主框架；脚本回报考
            // 日记（去重），不回传 cookie/页面内容
            configuration.userContentController
                .add(context.coordinator,
                     name: "lvguoNativeHints")
            if let script = WebNativeHintsScript.make(
                target: target, hints: hints) {
                configuration.userContentController
                    .addUserScript(WKUserScript(
                        source: script,
                        injectionTime: .atDocumentStart,
                        forMainFrameOnly: true))
            }
            // nativeHints.injectScript（新口径）：
            // 门控在 injectScriptSource（域名/主
            // 框架/每页一次/需重登不执行），只主
            // 框架 documentStart 注入；日记只记
            // 长度不记脚本内容
            if let inject = WebNativeHintsScript
                .injectScriptSource(
                    target: target, hints: hints) {
                configuration.userContentController
                    .addUserScript(WKUserScript(
                        source: inject,
                        injectionTime: .atDocumentStart,
                        forMainFrameOnly: true))
                DiaryStore.shared.add(
                    "nativeHints injectScript已装 平台="
                        + target.accountId
                        + " 长\(hints.injectScript.count)")
            }
            // preloadUrls 只 TLS 预热不打接口；
            // sessionWarm 靠与登录共用的持久化
            // cookie 库天然满足（只注入不探活，
            // 宿主不后台校验登录态）
            // 主路线/回退原页域名一并预热（同安卓
            // 390），不只 hints 给的 origin
            WebPreconnect.warm(
                urls: hints.preloadUrls
                    + [target.url.absoluteString]
                    + (target.fallbackURL.map {
                        [$0.absoluteString]
                    } ?? []))
            DiaryStore.shared.add(
                "内嵌网页原生化："
                    + (hints.platform.isEmpty
                       ? target.platform : hints.platform)
                    + " hints 藏\(hints.hideSelectors.count)"
                    + "/播\(hints.playSelectors.count)"
                    + "/清\(hints.qualityLabels.count)"
                    + "，预连接\(hints.preloadUrls.count)"
                    + (hints.sessionWarmEnabled
                       ? "，sessionWarm只注入cookie不探活"
                       : "")
                    + (target.route.isEmpty
                       ? "" : "，路线\(target.route)")
                    + (target.fallbackURL == nil
                       ? "" : "，原页回退已备"))
        }
        if target.captureEnabled {
            // 截流 hook：document-start 进每 frame
            // （含跨域 iframe，腾讯 txp/优酷播放器
            // 常在子 frame 发取流请求），赶在官方
            // JS 发请求前装好；JS 侧只进本平台域，
            // 原生桥再按账号槽位验 frame origin
            configuration.userContentController
                .add(context.coordinator,
                     name: "lvguoStream")
            configuration.userContentController
                .addUserScript(WKUserScript(
                    source: WebStreamCaptureScript.source(
                        accountId: target.accountId),
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: false))
            DiaryStore.shared.add(
                "截流已装：平台\(target.accountId)"
                    + "，验过主流切原生播放器，"
                    + "验不过留网页播放")
        }
        // 进度/开播回报（181）：无条件装每 frame，
        // 卡死看守与历史回写不依赖 hints/截流
        configuration.userContentController
            .add(context.coordinator,
                 name: "lvguoProgress")
        configuration.userContentController
            .addUserScript(WKUserScript(
                source: WebProgressScript.source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false))
        let webView = WKWebView(
            frame: .zero, configuration: configuration)
        // UA 与登录/模块取流一致，会话指纹不分叉；
        // deviceFingerprint UA 可达时优先（固定身份）
        webView.customUserAgent = target.effectiveUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        // 锁滚动只认 hints.lockScroll 且非需重登
        // （181）：旧版有 hints 就锁，源显式关/
        // 需重登登录页都滚不动
        if let hints, hints.lockScroll,
           !target.needsRelogin {
            webView.scrollView.isScrollEnabled = false
            webView.scrollView.bounces = false
        }
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        context.coordinator.webView = webView
        context.coordinator.loadedToken = reloadToken
        // 首载走 beginInitialLoad（189）：爱优腾
        // 先等会话注入再加载 embed 认 VIP 最高清
        context.coordinator.beginInitialLoad(
            webView, target: target)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.target = target
        context.coordinator.onLoading = onLoading
        context.coordinator.onError = onError
        context.coordinator.onBlockedScheme = onBlockedScheme
        context.coordinator.onFallback = onFallback
        context.coordinator.onPlaying = onPlaying
        context.coordinator.onStalled = onStalled
        context.coordinator.onControlState = onControlState
        if context.coordinator.controlToken
            != controlToken {
            context.coordinator.controlToken =
                controlToken
            context.coordinator.sendControl(
                controlCommand, in: uiView)
        }
        if context.coordinator.loadedToken != reloadToken {
            context.coordinator.loadedToken = reloadToken
            // 刷新前停声防双声残留（181）
            context.coordinator.stopAllMedia(in: uiView)
            // 待手动回退（195）：重试/刷新直达官方
            // 页，不受回退冷却门控（冷却只拦自动
            // 打，不封死官方页）；无待回退才照常
            // 刷新当前页
            if context.coordinator
                .consumeManualFallback(uiView) {
                return
            }
            // 刷新后自动播放兜底要能重新注入，
            // 旧空白看守作废（防刷新中误判回退）
            context.coordinator.noteManualReload()
            // 刷新当前页（页内已选集/跳转不回原始
            // URL）；还没加载出 URL 才载目标地址
            if uiView.url != nil {
                uiView.reload()
            } else {
                uiView.customUserAgent =
                    target.effectiveUserAgent
                uiView.load(URLRequest(url: target.url))
            }
        }
    }

    static func dismantleUIView(
        _ uiView: WKWebView, coordinator: Coordinator
    ) {
        uiView.configuration.userContentController
            .removeScriptMessageHandler(
                forName: "lvguoNativeHints")
        uiView.configuration.userContentController
            .removeScriptMessageHandler(
                forName: "lvguoStream")
        uiView.configuration.userContentController
            .removeScriptMessageHandler(
                forName: "lvguoProgress")
        // 关页补报最后进度（181）：JS pause 回报
        // 可能赶不上拆除，宿主存的最后位置兜底
        coordinator.markDismantled()
        coordinator.flushProgress()
        uiView.stopLoading()
        // 关页即停声（含跨域 iframe，181）：主
        // frame 停自己的并 postMessage 转发各
        // frame，旧版只停主 frame，iframe 播放
        // 器双声残留
        coordinator.stopAllMedia(in: uiView)
    }

    final class Coordinator: NSObject, WKNavigationDelegate,
        WKUIDelegate, WKScriptMessageHandler {
        var onLoading: (Bool) -> Void
        var onError: (String?) -> Void
        var onBlockedScheme: () -> Void = {}
        var onFallback: () -> Void = {}
        var onPlaying: () -> Void = {}
        var onStalled: () -> Void = {}
        var onControlState:
            (Double, Double, Bool, Double) -> Void =
                { _, _, _, _ in }
        var controlToken = 0
        /// 真开始播（JS playing 事件）：卡死看守
        /// 与耗时日记据此判定，不拿 didFinish 冒充
        private var playingSeen = false
        private var loadStartedAt = Date()
        private var stallToken = 0
        /// 无边框主路线回退（1.0.4）：只回退一次，
        /// 回退页再失败摆错误页重试，不来回跳
        var fallbackURL: URL?
        var route: String = ""
        var needsRelogin = false
        private var fallbackTried = false
        /// 待手动回退（195）：自动回退被冷却拦下、
        /// 命中风控验证页、或 embed 加载完无视频
        /// 元素时置位——冷却只拦自动打官方页，
        /// 不封死官方页；用户点重试/刷新即直达
        /// 官方页（手动意图，不受冷却门控）。
        /// 旧版重试只 reload 当前 embed/失败页，
        /// 冷却期内永远到不了官方页
        private var pendingManualFallback = false
        /// 多线路聚合状态（198）：已试线地址集
        /// （每线只试一次串行）、裸开兜底已试
        private var triedLineURLs = Set<String>()
        private var bareRetryTried = false
        /// 切线后 hints 纠正（199）：切到某线/
        /// 回退官方页后记当前线 route，页面
        /// 重定向改址匹配不上线路表时，宿主在
        /// didCommit/didFinish 经 __lvguoSetLine
        /// 把 JS 的 route/borderless 纠到当前线；
        /// nil=仍在主线，JS 自行判定不干预
        private var hintsLineRoute: String? = nil
        private var lineSwitching = false
        /// 主路线已首次加载完成：之后的页内导航
        /// （登录/选集/付费墙）失败不再 yank 回
        /// 原页，只有空白看守还能触发回退
        private var mainRouteFinished = false
        private var watchdogToken = 0
        /// WebContent 进程终止恢复只试一次
        /// （191 #487 兜底）：防终止-重载循环
        private var contentProcessRecovered = false
        weak var webView: WKWebView?
        var loadedToken = 0
        var autoplayInjected = false
        var hasNativeHints = false
        /// 当前页实际 UA（196）：爱奇艺回退官方
        /// 页切移动 UA 后，截流验流/本地播放头
        /// 必须跟当前页一致，不拿桌面指纹头去
        /// 拉移动页签出的流
        private var currentUserAgent = ""
        private var blockedSchemeLogged = false
        private var hintEventsLogged = Set<String>()
        /// 截流目标与状态（179）：候选池/去重集/
        /// 网页正片进度（广告短进度不进这里）
        var target: WebPlaybackTarget?
        private var capturedCandidates:
            [CapturedStreamCandidate] = []
        /// 去重键 -> 上次验流时刻（202）：优酷
        /// 同址清单随分段推进长大，旧版一址只验
        /// 一次，196 秒短流验过后整集主流同址
        /// 再到被去重吞掉。30 秒后同键可重验
        private var captureSeen: [String: Date] = [:]
        private var captureVerifyCount = 0
        private var captureCapLogged = false
        /// 同键重验次数（202 核验）：周期重扫每
        /// 30 秒重报同址，单键封顶重验 3 次防
        /// 验流反复打官方+烧穿总封顶
        private var captureKeyVerifyCounts:
            [String: Int] = [:]
        private var capturePublished = false
        private var capturePublishToken = 0
        private var captureWebPosition = 0.0
        private var captureWebDuration = 0.0
        private var captureRejectLogged = false
        private var captureFirstAt: Date?
        /// 试看状态：页内试看标记/试看时长（秒）。
        /// 试看流绝不切本地、不写历史，继续等正
        /// 片；正片时长确认后清掉
        private var trialPageSeen = false
        private var trialWebDuration = 0.0
        private var trialLogged = false
        /// 试看久等看守令牌（197）：刷新/回退作废
        private var trialStallToken = 0
        private var trialStallScheduled = false
        /// 已拆除标记：切原生后网页页没被撤下 =
        /// 调用方没接管，超时回网页播放不黑屏
        private var dismantled = false
        /// 网页进度回写节流（181）：位置变化
        /// >=4 秒或距上次 >=10 秒才回调落历史
        private var lastProgressPos = -1.0
        private var lastProgressAt = Date.distantPast
        private var stallNotified = false
        /// 看守触发账本（202 腾讯看守沉默）：
        /// 三档看守各自记已触发，周期兜底据此
        /// 补触发漏掉的档位，不重复摆错误
        private var noVideoProbeDone = false
        private var stallErrorDone = false
        /// 空 video 候选账本（203 爱奇艺 www
        /// 页 video=1 ready=0 dur=-1 不切 lite）：
        /// 12 秒首探命中空壳只记候选，16 秒复探
        /// 仍全空才判无画面切线，慢网缓冲不误切
        private var emptyVideoCandidate = false
        private var emptyVideoProbeDone = false
        private var emptyLoadingExtended = false
        /// 同址刚切过原生又回来=原生播不好，3 分钟
        /// 内留网页兜底不循环横跳（同安卓 421）；
        /// 只存地址哈希+时刻，不存完整 URL
        private static var capturePublishedAt:
            [String: Date] = [:]

        /// 真开始播统一入口（hints/进度脚本共用，
        /// 181）：无 hints 时看守靠这里解除
        func notePlaying() {
            guard !playingSeen else { return }
            playingSeen = true
            stallNotified = false
            pendingManualFallback = false
            // 真播起来清回退冷却（192）：官方已放
            // 行，后续集失败可正常回退一次
            var dict = UserDefaults.standard.dictionary(
                forKey: "webFallbackCooldown")
                as? [String: Double] ?? [:]
            if dict.removeValue(
                forKey: fallbackCooldownKey) != nil {
                UserDefaults.standard.set(
                    dict, forKey: "webFallbackCooldown")
            }
            DiaryStore.shared.add(
                "内嵌网页播放已开始："
                    + "\(route.isEmpty ? "主" : route)路线"
                    + " 耗时\(Int(Date().timeIntervalSince(loadStartedAt) * 1000))ms")
            onPlaying()
        }

        /// 时长吻合判定（181）：容差取 25% 与
        /// 120 秒较大者，片头片尾/版本差异不误
        /// 杀，错集/合集/预告时长差远超此界
        static func durationMatches(
            _ candidate: Double, reference: Double
        ) -> Bool {
            guard reference > 100 else { return true }
            return abs(candidate - reference)
                <= max(reference * 0.25, 120)
        }

        /// 试看时长上限（秒）：三家试看多在
        /// 209–360 秒，取 420 封顶。无可信预期
        /// 时长时 <=420 一律按试看嫌疑处理（不
        /// 切本地、不写历史、等正片），真短集留
        /// 网页播也不误切
        static let trialDurationCap = 420.0
        /// 无预期时可直接认正片的时长下限：试看
        /// 很少给到 15 分钟；420–900 之间要网页
        /// 正片时长佐证+延长观察才切
        static let fullDurationFloor = 900.0

        /// 可信预期时长：<=420 的预期多半是被试
        /// 看污染的历史时长（试看 209 写进历史
        /// 后又被当预期，试看与它吻合、正片反被
        /// 拒），不作参考按未知处理
        static func effectiveExpected(
            _ target: WebPlaybackTarget?
        ) -> Double {
            guard let expected = target?.expectedDuration,
                  expected > trialDurationCap
            else { return 0 }
            return expected
        }

        func markDismantled() {
            dismantled = true
        }

        /// 候选可否切本地（试看过滤总闸，入池与
        /// 发布双查）：标记流已在桥入口拒掉，这里
        /// 查时长口径——有可信预期须吻合；无预期
        /// 短流不切、中长流须网页正片时长佐证且
        /// 页内无试看标记；与已知试看时长吻合的
        /// 一律不切。返回 false = 继续等正片
        private func publishable(
            _ candidate: CapturedStreamCandidate,
            target: WebPlaybackTarget
        ) -> Bool {
            let dur = candidate.duration
            guard dur > 100, candidate.audioPaired
            else { return false }
            // 源主流门槛（198）：低于 minMain
            // （预期 85%）的短段不切原生
            if target.minMainDuration > 420,
               dur < target.minMainDuration {
                return false
            }
            // 页内试看标记在场：与已知试看时长吻合
            // 的流任何长度都不切；中短流（<900）除非
            // 明显长于已知试看时长（正片到了）也不切
            // ——有预期时长时短集试看与预期容差内
            // 吻合旧版会抢切，试看绝不切本地
            if trialPageSeen {
                if trialWebDuration > 100,
                   Self.durationMatches(
                       dur, reference: trialWebDuration) {
                    return false
                }
                if dur < Self.fullDurationFloor,
                   !(trialWebDuration > 100
                     && dur > trialWebDuration * 1.5) {
                    return false
                }
            }
            let expected = Self.effectiveExpected(target)
            if expected > 0 {
                // 201 分段防切：预期本身 <900 多半
                // 是历史分段时长污染（源真预期整集
                // 通常 >=900），与分段流吻合也不切，
                // 留网页播全段不刷新
                if dur < Self.fullDurationFloor,
                   expected < Self.fullDurationFloor {
                    return false
                }
                return Self.durationMatches(
                    dur, reference: expected)
            }
            if dur <= Self.trialDurationCap {
                return false
            }
            if trialWebDuration > 100,
               dur < Self.fullDurationFloor,
               Self.durationMatches(
                   dur, reference: trialWebDuration) {
                return false
            }
            // 明显长于已知试看时长 = 正片到了，
            // 不再等网页时长佐证（网页还停在试
            // 看画面时正片流先到）
            if trialWebDuration > 100,
               dur > trialWebDuration * 1.5,
               dur >= Self.fullDurationFloor {
                return true
            }
            if dur >= Self.fullDurationFloor {
                return true
            }
            // 201 优酷时长几分钟：420–900 无预期
            // 不切。旧版拿网页时长互证放行，但优
            // 酷网页时长与截流时长同是分段值，同
            // 源互证必然吻合，几分钟分段被当正片
            // 切原生、播完刷新。无预期只认 >=900
            // 整集，短集留网页播不误切
            return false
        }

        /// 试看久等出口（197 爱奇艺只播一小段）：
        /// 试看开播解除 16/25 秒看守，30 秒仍无
        /// 正片时长确认记日记+唤顶栏给刷新出口，
        /// 不摆错误盖画面、不自动重载招风控。
        /// 独立调度标记：试看标记流先到置
        /// trialLogged 时定时器照样装，不顺序失效
        private func scheduleTrialStallIfNeeded() {
            guard !trialStallScheduled else { return }
            trialStallScheduled = true
            trialStallToken += 1
            let token = trialStallToken
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 30
            ) { [weak self] in
                guard let self,
                      token == self.trialStallToken,
                      self.captureWebDuration
                          <= Self.trialDurationCap,
                      !self.capturePublished,
                      !self.dismantled
                else { return }
                // 多线路（198）：当前线小段风险且
                // 有未试全段线，试看久等切下一线
                // （爱奇艺 lite 小段→www 全段），
                // 不干等试看播完；无可切线才唤顶栏
                if let webView = self.webView,
                   self.tryNextLine(
                       webView, token: "trialSegment",
                       reason: "试看小段无正片") {
                    return
                }
                DiaryStore.shared.add(
                    "网页试看30秒仍无正片，"
                        + "唤顶栏给刷新出口 平台="
                        + (self.target?.accountId ?? ""))
                self.onStalled()
            }
        }

        /// 网页正片进度（181）：位置允许减小
        /// （用户在网页里回拖/重播，旧版只增不
        /// 减，续播点永远钉在最远处）；时长与
        /// 预期/已知正片差太远的是广告/预告，
        /// 不进续播点也不写历史。节流后回调
        /// onWebProgress 落历史
        func noteWebProgress(
            pos: Double, dur: Double, force: Bool,
            trial: Bool = false
        ) {
            // 页内回报净化（181 合并核验）：inf/NaN
            // 时长旧守门放行（inf>100 且 pos<=inf），
            // 后续 Int 转换/续播点直接崩或钉死
            let pos = sanitizedSeconds(pos)
            let dur = sanitizedSeconds(dur)
            guard dur > 100, pos <= dur + 5
            else { return }
            let expected = Self.effectiveExpected(target)
            // 试看过滤（不错写历史）：与可信预期
            // 差大、页内试看标记且时长不够正片、
            // 无预期时短时长（试看 209 秒旧版直接
            // 当正片写历史+当截流佐证抢切）一律
            // 只记试看时长，不进续播点/历史
            let trialSuspect: Bool
            if target?.accountId == "youku", !trial {
                // 204 优酷定版网页播：分段时长是正片
                // 下发形态不是试看，进度必须落历史，
                // 否则关页续播永远停在进页那一刻；
                // 页内真试看标记仍走下面试看过滤
                trialSuspect = false
            } else if trial, dur < Self.fullDurationFloor {
                // 页内试看标记 + 中短时长：即使与
                // 预期容差内吻合也按试看（短集试看
                // 不写历史、不作截流佐证）
                trialSuspect = true
            } else if expected > 0 {
                trialSuspect = !Self.durationMatches(
                    dur, reference: expected)
            } else if trial {
                trialSuspect = dur < Self.fullDurationFloor
            } else {
                trialSuspect = dur <= Self.trialDurationCap
            }
            if trialSuspect {
                if trial { trialPageSeen = true }
                trialWebDuration = max(
                    trialWebDuration, dur)
                if !trialLogged {
                    trialLogged = true
                    DiaryStore.shared.add(
                        "网页试看时长\(safeSecondsInt(dur))秒"
                            + "不写历史不作截流佐证，"
                            + "等正片 平台="
                            + (target?.accountId ?? ""))
                }
                // 试看久等只认页内试看标记（198）：
                // 优酷全段播时网页时长报分段短值
                // 旧版误报试看唤顶栏；无标记短时长
                // 不调度、不误判
                if trial { scheduleTrialStallIfNeeded() }
                return
            }
            // 正片时长确认：清试看状态，后续候选
            // 按正片口径判定
            if dur > Self.trialDurationCap {
                trialPageSeen = false
                trialWebDuration = 0
            }
            // 页内换集嫌疑（181）：时长大变且位置
            // 回到开头，清截流池按新集重新截，
            // 旧集候选不许切到新集画面上
            if captureWebDuration > 100,
               !Self.durationMatches(
                   dur, reference: captureWebDuration),
               pos < 15, !capturePublished {
                capturedCandidates = []
                captureSeen = [:]
                captureVerifyCount = 0
                captureCapLogged = false
                captureKeyVerifyCounts = [:]
                captureFirstAt = nil
                capturePublishToken += 1
            }
            captureWebPosition = pos
            captureWebDuration = dur
            guard let target,
                  let onWebProgress = target.onWebProgress
            else { return }
            let now = Date()
            guard force
                    || abs(pos - lastProgressPos) >= 4
                    || now.timeIntervalSince(
                        lastProgressAt) >= 10
            else { return }
            lastProgressPos = pos
            lastProgressAt = now
            onWebProgress(pos, dur)
        }

        /// 关页补报最后已知进度（181）
        func flushProgress() {
            // captureWebDuration 只存过试看过滤的
            // 正片时长；再卡一道上限，试看进度
            // 关页也不补写历史
            guard captureWebDuration > 100,
                  captureWebDuration
                    > Self.trialDurationCap
                    || target?.accountId == "youku",
                  captureWebPosition > 0,
                  let onWebProgress = target?.onWebProgress
            else { return }
            onWebProgress(
                captureWebPosition, captureWebDuration)
        }

        /// 停全部媒体含跨域 iframe（181）：主
        /// frame 自停 + postMessage 转发，hook/
        /// 进度脚本在各 frame 收到即停并再转发
        func stopAllMedia(in webView: WKWebView) {
            webView.evaluateJavaScript(
                "document.querySelectorAll('video,audio')"
                    + ".forEach(function(v){"
                    + "try{v.pause();v.muted=true;}"
                    + "catch(e){}});"
                    + "document.querySelectorAll('iframe')"
                    + ".forEach(function(fr){"
                    + "try{fr.contentWindow.postMessage("
                    + "'lvguoStopMedia','*');}"
                    + "catch(e){}});",
                completionHandler: nil)
        }

        /// 宿主控件命令（203）：主 frame 自发 +
        /// 转发各 iframe，进度脚本在有正片
        /// video 的 frame 执行（暂停/快进退/
        /// 拖进度/倍速），短广告不接管
        func sendControl(
            _ command: String, in webView: WKWebView
        ) {
            guard !command.isEmpty,
                  command.allSatisfy({
                      $0.isLetter || $0.isNumber
                          || $0 == ":" || $0 == "-"
                          || $0 == "."
                  })
            else { return }
            DiaryStore.shared.add(
                "网页播放控件命令 \(command) 平台="
                    + (target?.accountId ?? ""))
            // 只发主 frame（203 核验 P0）：主
            // frame 无正片 video 时进度脚本自己
            // 转发子 frame；宿主再直发 iframe 会
            // 双发，toggle 自我抵消、seek 变双倍
            webView.evaluateJavaScript(
                "window.postMessage('lvguoCtl:"
                    + command + "','*');",
                completionHandler: nil)
        }

        /// nativeHints 脚本回报：只记事件名+短详情，
        /// 同事件去重不刷屏；页面可伪造，故详情截断
        /// 且不据此做任何动作
        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            if message.name == "lvguoStream" {
                handleStreamMessage(message)
                return
            }
            if message.name == "lvguoProgress" {
                guard let body = message.body
                        as? [String: Any] else { return }
                let event = body["event"] as? String ?? ""
                let pos = (body["pos"] as? NSNumber)?
                    .doubleValue ?? 0
                let dur = (body["dur"] as? NSNumber)?
                    .doubleValue ?? 0
                if event == "playing" {
                    notePlaying()
                }
                // 控件状态回报（203）：不走试看过滤
                // ——优酷分段时长 196 秒在 noteWeb
                // Progress 被判试看早退，底栏拿不到
                // 位置/时长就永远不显示。但短广告
                // （<=60 秒，控件不接管同口径）不
                // 回报，数值净化防页面灌超大值崩
                // formatWebTime（核验 P1/P2）
                if dur > 60, dur.isFinite,
                   dur <= 6 * 3600 {
                    let safePos = pos.isFinite
                        ? min(max(pos, 0), dur) : 0
                    let rawRate = (body["rate"]
                        as? NSNumber)?.doubleValue ?? 1
                    onControlState(
                        safePos, dur,
                        (body["paused"] as? Bool)
                            ?? (event == "pause"),
                        rawRate.isFinite
                            && rawRate >= 0.25
                            && rawRate <= 4
                            ? rawRate : 1)
                }
                noteWebProgress(
                    pos: pos, dur: dur,
                    force: event == "pause"
                        || event == "ended",
                    trial: (body["trial"] as? Bool)
                        ?? false)
                return
            }
            guard message.name == "lvguoNativeHints",
                  let body = message.body as? [String: Any]
            else { return }
            let event = String(
                (body["event"] as? String ?? "")
                    .prefix(24))
            let detail = String(
                (body["detail"] as? String ?? "")
                    .prefix(40))
            if event == "playing" {
                notePlaying()
                return
            }
            // playclick（197）：自动播到底点了播放
            // 钮还是中央进日记，腾讯不播时分得清
            // 是没点、点了没反应还是选择器全 miss
            guard event == "quality"
                    || event == "fullscreen"
                    || event == "playclick"
            else { return }
            let key = event + "|" + detail
            guard hintEventsLogged.count < 4,
                  hintEventsLogged.insert(key).inserted
            else { return }
            DiaryStore.shared.add(
                "内嵌网页原生化回报：\(event)"
                    + (detail.isEmpty ? "" : " \(detail)"))
        }


        /// 刷新/回退原页清截流池：新页主流与旧页
        /// 同址时不被旧去重集吞掉永不进原生
        private func resetCapture() {
            capturePublishToken += 1
            capturedCandidates = []
            captureSeen = [:]
            captureVerifyCount = 0
            captureCapLogged = false
            captureKeyVerifyCounts = [:]
            captureFirstAt = nil
            captureRejectLogged = false
            // 发布标记一并清（旧版不清：切过原生
            // 又回网页/刷新后截流永久关闭）；试看
            // 状态按新页重新判定
            capturePublished = false
            trialPageSeen = false
            trialWebDuration = 0
            trialLogged = false
            trialStallToken += 1
            trialStallScheduled = false
            // 网页进度不清（181）：刷新/回退原页
            // 还是同一集，清掉后截流续播点退回
            // 历史旧点；换集由 noteWebProgress
            // 时长大变判定清池
        }

        /// 截流桥入口：origin 双收窄（frame 安全源
        /// + 页内 base 均须三家域）、流地址白名单
        /// （https/非广告域/分类器认的清单或 mp4/
        /// 无广告路径）、清单限长，防任意 frame
        /// 伪造 stream 事件灌假流
        private func handleStreamMessage(
            _ message: WKScriptMessage
        ) {
            guard let target, target.captureEnabled,
                  !capturePublished,
                  let body = message.body as? [String: Any]
            else { return }
            let frameHost = message.frameInfo.request.url?
                .host
                ?? message.frameInfo.securityOrigin.host
            // origin 按当前平台收窄（cookie/截流
            // 隔离）：别家 frame/base 一律不认，
            // 旧版三家域全放行可串台截流
            guard WebStreamCapture.hostInScope(
                      frameHost,
                      accountId: target.accountId),
                  let base = body["base"] as? String,
                  WebStreamCapture.hostInScope(
                      URL(string: base)?.host,
                      accountId: target.accountId)
            else { return }
            let pos = (body["pos"] as? NSNumber)?
                .doubleValue ?? 0
            let dur = (body["dur"] as? NSNumber)?
                .doubleValue ?? 0
            // 进度统一走 noteWebProgress（181）：
            // 允许回拖减小、预期时长过滤、回写
            // 历史；旧版只增不减钉死最远点。试看
            // 标记一并传，试看进度不写历史
            noteWebProgress(
                pos: pos, dur: dur, force: false,
                trial: (body["trial"] as? Bool) ?? false)
            if (body["event"] as? String) == "time" {
                return
            }
            let rawURL = body["url"] as? String ?? ""
            let playlist = body["playlist"] as? String ?? ""
            guard playlist.count <= 700_000 else { return }
            var streamURL: URL?
            if !rawURL.isEmpty {
                guard rawURL.count < 4096,
                      let url = URL(string: rawURL),
                      url.scheme?.lowercased() == "https",
                      let host = url.host,
                      !WebStreamCapture.isAdHost(host),
                      // DASH 不入候选（181，系统核不播）
                      WebStreamCapture.kind(for: url) != nil,
                      WebStreamCapture.kind(for: url) != .dash
                else { return }
                let lower = rawURL.lowercased()
                guard !lower.contains("/ad/"),
                      !lower.contains("/ads/"),
                      !lower.contains("advert")
                else { return }
                streamURL = url
            }
            guard streamURL != nil
                    || playlist.contains("#EXTM3U")
            else { return }
            // 试看标记流绝不切本地：不入池、不验
            // 流发请求（防风控），继续等正片流；
            // 同址去重不占位，正片换址照常进来
            if WebStreamCapture.hasTrialMarker(
                url: streamURL, playlist: playlist) {
                trialPageSeen = true
                if !trialLogged {
                    trialLogged = true
                    DiaryStore.shared.add(
                        "截流命中试看标记流，不切本地"
                            + "等正片 平台="
                            + target.accountId)
                }
                return
            }
            // 去重键带清单内容哈希（181）：同长
            // 不同档/不同集清单不互吞
            let playlistHash = playlist.isEmpty ? ""
                : SHA256.hash(data: Data(playlist.utf8))
                    .prefix(8)
                    .map { String(format: "%02x", $0) }
                    .joined()
            let key = rawURL + "|" + playlistHash
            // 202 去重重验+上限：同键 30 秒内不重
            // 验（防验流刷官方），过后可重验同址
            // 长大的清单；总验流封顶 160 次防分段
            // 清单灌爆，触顶记日记不静默吞主流
            let now = Date()
            if let last = captureSeen[key],
               now.timeIntervalSince(last) < 30 {
                return
            }
            if (captureKeyVerifyCounts[key] ?? 0) >= 3 {
                return
            }
            guard captureVerifyCount < 160 else {
                if !captureCapLogged {
                    captureCapLogged = true
                    DiaryStore.shared.add(
                        "截流验流触顶160次，留网页播放"
                            + " 平台=" + target.accountId)
                }
                return
            }
            captureSeen[key] = now
            captureVerifyCount += 1
            captureKeyVerifyCounts[key] =
                (captureKeyVerifyCounts[key] ?? 0) + 1
            if let streamURL,
               let at = Self.capturePublishedAt[
                   Self.captureHash(streamURL)],
               Date().timeIntervalSince(at) < 180 {
                if !captureRejectLogged {
                    captureRejectLogged = true
                    DiaryStore.shared.add(
                        "截流暂缓：同址刚切过原生，"
                            + "留网页播放防横跳 平台="
                            + target.accountId)
                }
                return
            }
            let referer = webView?.url ?? target.url
            // 验流/本地播放请求头 UA 与网页同一
            // 指纹 UA，会话指纹不分叉
            let userAgent = currentUserAgent.isEmpty
                ? target.effectiveUserAgent
                : currentUserAgent
            let moduleId = target.moduleId
            Task { [weak self] in
                var headers = [
                    "Referer": referer.absoluteString,
                    "User-Agent": userAgent,
                ]
                // Cookie 只带给流域名本身（cookie
                // 隔离）：内嵌清单无流域名时不带——
                // 旧版按 referer 取 cookie 塞进清单
                // 变体头，引擎拉分片时把会话发给任
                // 意 CDN 域。清单靠签名分片播
                if let streamURL {
                    let cookie = await WebStreamCapture
                        .cookieHeader(
                            moduleId: moduleId,
                            url: streamURL,
                            accountId: target.accountId,
                            cookieDomains:
                                target.cookieDomains)
                    if !cookie.isEmpty {
                        headers["Cookie"] = cookie
                    }
                }
                let candidate = await WebStreamVerifier
                    .verify(
                        url: streamURL,
                        playlistText: playlist,
                        headers: headers,
                        referer: referer)
                await MainActor.run { [weak self] in
                    self?.acceptCaptured(
                        candidate, target: target)
                }
            }
        }

        /// 验流结果入池：验不过（贴片/分片/未知
        /// 时长）只记一条状态日记留网页；与网页
        /// 正片时长差超 20% 拒（截到别的视频）
        private func acceptCaptured(
            _ candidate: CapturedStreamCandidate?,
            target: WebPlaybackTarget
        ) {
            guard !capturePublished else { return }
            guard let candidate else {
                if !captureRejectLogged {
                    captureRejectLogged = true
                    DiaryStore.shared.add(
                        "截流候选验不过（贴片/分片/"
                            + "未知时长），留网页播放 平台="
                            + target.accountId)
                }
                return
            }
            // 预期时长判定（181）：计划/历史/文案
            // 给的本集时长与流差太远 = 认错正片
            // （合集/下一集预加载/长预告/试看），
            // 拒；旧版只看 >100 秒，长视频全放行。
            // 预期 <=420 视为被试看污染的历史不
            // 作参考（effectiveExpected）
            let expected = Self.effectiveExpected(target)
            if expected > 0,
               !Self.durationMatches(
                   candidate.duration,
                   reference: expected) {
                if !trialLogged {
                    trialLogged = true
                    DiaryStore.shared.add(
                        "截流时长与预期不吻合 流="
                            + "\(safeSecondsInt(candidate.duration))秒"
                            + " 预期="
                            + "\(safeSecondsInt(expected))秒"
                            + "，不切本地等正片")
                }
                return
            }
            // 无可信预期时短流按试看拒（试看 209
            // 秒旧版与网页试看时长互证抢切本地，
            // 进本地后播完试看就卡死无下一集）
            if expected == 0,
               candidate.duration
                   <= Self.trialDurationCap {
                if !trialLogged {
                    trialLogged = true
                    DiaryStore.shared.add(
                        "截流短流\(safeSecondsInt(candidate.duration))秒"
                            + "无预期时长佐证，按试看"
                            + "不切本地等正片 平台="
                            + target.accountId)
                }
                return
            }
            // 与已知试看时长吻合任何长度不入池
            // （长试看 >900 旧版入池后发布总闸
            // dur>=900 直接放行抢切）
            if trialWebDuration > 100,
               Self.durationMatches(
                   candidate.duration,
                   reference: trialWebDuration) {
                return
            }
            // 网页正片时长不吻合拒（截到别的视
            // 频）；但流明显长于网页时长时网页
            // 多半是未标记的长试看，正片流不许
            // 被它反杀，降级网页时长为试看记录
            if captureWebDuration
                   > Self.trialDurationCap,
               !Self.durationMatches(
                   candidate.duration,
                   reference: captureWebDuration) {
                if candidate.duration
                    > captureWebDuration * 1.4 {
                    trialWebDuration = max(
                        trialWebDuration,
                        captureWebDuration)
                    captureWebDuration = 0
                    captureWebPosition = 0
                } else {
                    if !captureRejectLogged {
                        captureRejectLogged = true
                        DiaryStore.shared.add(
                            "截流时长不吻合 流="
                                + "\(safeSecondsInt(candidate.duration))秒"
                                + " 网页="
                                + "\(safeSecondsInt(captureWebDuration))秒"
                                + "，留网页播放")
                    }
                    return
                }
            }
            let duplicate = capturedCandidates.contains {
                $0.variant.url == candidate.variant.url
                    && $0.variant.playlistText
                        == candidate.variant.playlistText
            }
            guard !duplicate else { return }
            if captureFirstAt == nil {
                captureFirstAt = Date()
            }
            capturedCandidates.append(candidate)
            DiaryStore.shared.add(
                "截流候选验过 平台=" + target.accountId
                    + " 类型="
                    + (candidate.isManifest
                       ? "清单" : "MP4")
                    + " 时长=\(safeSecondsInt(candidate.duration))秒"
                    + " 画质=\(candidate.variant.quality)P"
                    + " 池=\(capturedCandidates.count)")
            scheduleCapturePublish(target: target)
        }

        /// 发布窗口（181）：首候选起等最高档到
        /// 齐——旧版固定 2.5 秒且新候选重置，低
        /// 档先到高档晚到常抢切低档、候选 trickle
        /// 又无限拖。现首等 4 秒、新候选重置但
        /// 总等待封顶 8 秒；已拿到 >=1080 清单
        /// 只等 1.5 秒不干等
        private func scheduleCapturePublish(
            target: WebPlaybackTarget
        ) {
            capturePublishToken += 1
            let token = capturePublishToken
            let elapsed = captureFirstAt.map {
                Date().timeIntervalSince($0)
            } ?? 0
            let hasHigh = capturedCandidates.contains {
                $0.isManifest && $0.variant.quality >= 1080
            }
            var delay = hasHigh
                ? min(1.5, max(0.3, 8 - elapsed))
                : min(4.0, max(0.3, 8 - elapsed))
            // 无可信预期且池里只有中长流（420–
            // 900）：延长观察到首候选后 15 秒，
            // 给正片流/网页正片时长确认留窗口，
            // 防试看后段/长试看抢切；发布时再过
            // publishable 总闸
            if Self.effectiveExpected(target) == 0,
               !capturedCandidates.contains(where: {
                   $0.duration >= Self.fullDurationFloor
               }) {
                delay = max(delay, 15 - elapsed)
            }
            DispatchQueue.main.asyncAfter(
                deadline: .now() + delay
            ) { [weak self] in
                guard let self,
                      token == self.capturePublishToken
                else { return }
                self.publishCaptured(target: target)
            }
        }

        /// 切原生播放器：清单池优先于 mp4（分片
        /// 嫌疑）、默认最高画质、续播点网页正片
        /// 进度优先无则历史进度；选核走 PlayerPage
        /// 既有自动链（系统优先、内置兜底）
        private func publishCaptured(
            target: WebPlaybackTarget
        ) {
            guard !capturePublished,
                  let onCaptured = target.onCaptured
            else { return }
            // 发布再过试看总闸（入池后试看标记/
            // 网页时长可能才到）：不过闸的不切，
            // 池里留着等正片/佐证，不误切不错杀
            var pool = capturedCandidates.filter {
                publishable($0, target: target)
            }
            if pool.contains(where: { $0.isManifest }) {
                pool = pool.filter { $0.isManifest }
            }
            // 同桶比码率再比高度（181）
            pool.sort {
                if $0.variant.quality
                    != $1.variant.quality {
                    return $0.variant.quality
                        > $1.variant.quality
                }
                if $0.bandwidth != $1.bandwidth {
                    return $0.bandwidth > $1.bandwidth
                }
                return $0.height > $1.height
            }
            // 同画质只留最高码率一条进清晰度菜单，
            // 其余地址并入备用线路（181）：旧版
            // 同档多条并列，菜单重复且恢复链乱切
            var deduped: [CapturedStreamCandidate] = []
            for candidate in pool {
                if let index = deduped.firstIndex(
                    where: {
                        $0.variant.quality
                            == candidate.variant.quality
                    }) {
                    if candidate.audioPaired,
                       deduped[index].audioPaired,
                       candidate.variant.playlistText == nil,
                       deduped[index].variant.playlistText == nil,
                       let url = candidate.variant.url,
                       url != deduped[index].variant.url,
                       !deduped[index].variant.backupUrls
                           .contains(url) {
                        deduped[index].variant.backupUrls
                            .append(url)
                    }
                } else {
                    deduped.append(candidate)
                }
            }
            pool = deduped
            guard let best = pool.first,
                  best.variant.url != nil
                      || !(best.variant.playlistText
                          ?? "").isEmpty
            else {
                // 候选都在等佐证/正片：60 秒内每
                // 5 秒复查一次（网页正片时长确认
                // 后即可切），超时留网页播放不横跳
                if !capturedCandidates.isEmpty,
                   let firstAt = captureFirstAt,
                   Date().timeIntervalSince(firstAt)
                       < 60 {
                    capturePublishToken += 1
                    let token = capturePublishToken
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + 5
                    ) { [weak self] in
                        guard let self,
                              token
                                  == self.capturePublishToken,
                              !self.capturePublished
                        else { return }
                        self.publishCaptured(
                            target: target)
                    }
                }
                return
            }
            capturePublished = true
            // 续播点净化（181 合并核验）：>1 秒才
            // 续播（片头零点不跳），非有限/超时长
            // 一律归 0 从头，不把 inf/NaN 交引擎
            let webPos = sanitizedSeconds(captureWebPosition)
            let webDur = sanitizedSeconds(captureWebDuration)
            let histStart = sanitizedSeconds(target.historyStart)
            let bestDur = sanitizedSeconds(best.duration)
            let start: Double
            if webDur > 100, webPos > 1,
               webPos < min(webDur, bestDur) - 5 {
                start = webPos
            } else if histStart > 1,
                      histStart < bestDur - 5 {
                start = histStart
            } else {
                start = 0
            }
            let request = PlaybackRequest(
                url: best.variant.url,
                playlistText: best.variant.playlistText,
                headers: best.variant.headers,
                title: target.title,
                startPosition: start,
                variants: pool.map(\.variant),
                quality: best.variant.quality,
                sourceId: target.moduleId,
                // 内核记忆分平台（181 合并核验）：
                // 三平台共用模块 id，不填 platformId
                // 腾讯播成功的内核会被爱奇艺/优酷套用
                platformId: target.accountId,
                expectedDuration: bestDur
            ).applyingHost403Preference(
                logContext: "截流起播")
            for candidate in pool {
                if let url = candidate.variant.url {
                    Self.capturePublishedAt[
                        Self.captureHash(url)] = Date()
                }
            }
            DiaryStore.shared.add(
                "截流切原生播放器 平台=" + target.accountId
                    + " 画质=\(best.variant.quality)P"
                    + " 变体=\(pool.count)"
                    + " 续播=\(safeSecondsInt(start))秒"
                    + " 系统核优先内置其次")
            // 网页视频停声让位（含 iframe，181），
            // 原生页接管画面不双声
            if let webView {
                stopAllMedia(in: webView)
            }
            onCaptured(request)
            // 失败回网页：调用方正常接管会先撤下
            // 网页页（dismantle）；6 秒后网页页还
            // 在 = 原生页没接上（呈现被守卫吞掉
            // 等），恢复网页播放并重开截流，不留
            // 停声黑屏。选集/连播由调用方 session
            // 承接（详情/历史 makeCapturedSession
            // + resolveCapturedEpisode 已接）
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 6
            ) { [weak self] in
                guard let self, !self.dismantled,
                      self.capturePublished,
                      let webView = self.webView
                else { return }
                DiaryStore.shared.add(
                    "截流切原生未被接管，回网页播放"
                        + " 平台=" + target.accountId)
                self.resetCapture()
                webView.evaluateJavaScript(
                    "document.querySelectorAll('video')"
                        + ".forEach(function(v){"
                        + "try{v.muted=false;"
                        + "var p=v.play();"
                        + "if(p&&p.catch)p.catch("
                        + "function(){});}catch(e){}});",
                    completionHandler: nil)
            }
        }

        private static func captureHash(_ url: URL) -> String {
            SHA256.hash(
                data: Data(url.absoluteString.utf8))
                .prefix(8)
                .map { String(format: "%02x", $0) }
                .joined()
        }

        func noteManualReload() {
            resetCapture()
            autoplayInjected = false
            watchdogToken += 1
            noteLoadStarted()
        }

        /// 打开回退官方页统一入口（196）：爱奇艺
        /// 官方页切移动 UA（桌面 UA+fill 把画面
        /// 顶偏半屏空白），其余平台保持指纹 UA
        /// 认 VIP；截流 hook 是 document-start
        /// 全 frame 用户脚本，导航后自动重装，
        /// 这里只清候选池不关截流。自动播由
        /// hints 脚本（官方根域已放行）+ didFinish
        /// 通用补播双路承接
        private func loadFallbackPage(
            _ webView: WKWebView, url: URL
        ) {
            // 回退官方页即 page 线（199）：route
            // 与 hints 判定同步更新，不再顶着
            // embed 路线名播官方页
            route = "page"
            hintsLineRoute = "page"
            if target?.accountId == "iqiyi" {
                currentUserAgent =
                    ModuleHostBridge.defaultUserAgent
                webView.customUserAgent =
                    currentUserAgent
            }
            autoplayInjected = false
            webView.load(URLRequest(url: url))
        }

        /// 多线路聚合切线（198）：按 priority
        /// 串行试下一条 playable 线，每线只试
        /// 一次、playable=false 永不试（腾讯受
        /// 限 embed 恒 400 不硬打），每线用自带
        /// UA 不混身份。自动切线受回退冷却门控
        /// 防反复打官方招风控；手动重试绕冷却。
        /// 成功切线返回 true
        @discardableResult
        private func tryNextLine(
            _ webView: WKWebView, token: String,
            reason: String, manual: Bool = false
        ) -> Bool {
            guard let target, !lineSwitching,
                  !needsRelogin, !dismantled
            else { return false }
            if playingSeen, token != "trialSegment" {
                return false
            }
            // 201 腾讯/爱奇艺播放器出不来死门一：
            // 旧版全段线保护——当前线标全段预期
            // 时无画面不切走。腾讯 page 线标全段
            // 但页面无 video 无钮，保护把切线堵
            // 死、多线路聚合走不出去。无可见播
            // 放器已是当前线没出画面的实证（探针
            // 查可见尺寸），不再保护，切下一线；
            // 已开播不切的门在上面，优酷能播线
            // 不受影响
            var eligible = target.lines.filter {
                $0.playable
                    && !triedLineURLs.contains(
                        $0.url.absoluteString)
                    && $0.url != webView.url
                    && ($0.switchOn.isEmpty
                        || $0.switchOn.contains(
                            token.lowercased()))
            }
            // 死门二：switchOn 词表对不上 token
            // 时 eligible 全空、切线永不发生。无
            // 画面/试看小段是实证失败，词表没匹
            // 配上也认未试可播线串行试
            if eligible.isEmpty,
               token == "noVideo"
                || token == "trialSegment" {
                eligible = target.lines.filter {
                    $0.playable
                        && !triedLineURLs.contains(
                            $0.url.absoluteString)
                        && $0.url != webView.url
                }
            }
            // 试看切线优先全段线（198 核验）
            let next = token == "trialSegment"
                ? (eligible.first(
                    where: { $0.fullSegmentExpected })
                   ?? eligible.first)
                : eligible.first
            guard let next else { return false }
            // 死门三：旧版自动切一次就记 10 分钟
            // 回退冷却，第二次切线被冷却堵死走手
            // 动，多线路只走得出去一条。线路表是
            // 源声明的串行试线、每线只试一次，本
            // 集自动切线封顶 3 次防连环打官方，
            // 不再借回退冷却账本封死
            if !manual,
               triedLineURLs.count > 2 {
                pendingManualFallback = true
                onLoading(false)
                onStalled()
                onError(
                    "当前线路暂时不可用，点重试切换"
                        + "线路，或继续等待。")
                return false
            }
            if !manual, token != "noVideo",
               token != "trialSegment",
               fallbackCoolingDown() {
                pendingManualFallback = true
                DiaryStore.shared.add(
                    "多线路：\(reason)，回退冷却中"
                        + "不自动切线，手动重试切"
                        + (next.name.isEmpty
                           ? next.route : next.name))
                onLoading(false)
                onStalled()
                onError(
                    "当前线路暂时不可用，点重试切换"
                        + "线路，或继续等待。")
                return false
            }
            // 自动切线不再记回退冷却（201 死门
            // 三）：封顶靠 triedLineURLs 每线一
            // 次+本集自动切 2 次，冷却账本只管
            // 回退官方页不封线路表
            lineSwitching = true
            triedLineURLs.insert(
                next.url.absoluteString)
            if let fallback = fallbackURL,
               next.url == fallback {
                fallbackTried = true
            }
            pendingManualFallback = false
            route = next.route.isEmpty
                ? route : next.route
            // 切线 hints 更新（199）：记当前线
            // route 供 didCommit/didFinish 纠正
            // JS；线 route 未声明且切的是回退
            // 官方页按 page，未声明又非回退不
            // 干预（JS 线路表匹配/主线判定兜底，
            // 不擅自放宽 embed 安全模式）
            hintsLineRoute = !next.route.isEmpty
                ? next.route
                : (fallbackURL != nil
                    && next.url == fallbackURL
                    ? "page" : nil)
            if hintsLineRoute == "page" {
                route = "page"
            }
            watchdogToken += 1
            resetCapture()
            autoplayInjected = false
            stopAllMedia(in: webView)
            if !next.userAgent.isEmpty {
                currentUserAgent = next.userAgent
            } else if target.accountId == "iqiyi",
                      next.route != "embed" {
                // 切线 UA 不串台（201）：下一线没
                // 自带 UA 时旧版沿用上一线 UA，桌
                // 面 embed UA 带进爱奇艺 m 页排版
                // 顶偏/播放器出不来。lite/m 线回
                // 移动 UA，其余回目标生效 UA
                currentUserAgent =
                    ModuleHostBridge.defaultUserAgent
            } else if next.route == "embed",
                      !target.userAgent.isEmpty {
                // embed 线用源声明 UA，不带初始
                // lite 线的移动纠偏进桌面契约
                currentUserAgent = target.userAgent
            } else {
                currentUserAgent =
                    target.effectiveUserAgent
            }
            webView.customUserAgent = currentUserAgent
            noteLoadStarted()
            DiaryStore.shared.add(
                "多线路切换：\(reason)，切"
                    + (next.name.isEmpty
                       ? next.route : next.name)
                    + " 线路 priority="
                    + "\(next.priority) 平台="
                    + target.accountId)
            onError(nil)
            onLoading(true)
            onFallback()
            webView.load(URLRequest(url: next.url))
            lineSwitching = false
            return true
        }

        /// 裸开兜底（198 腾讯出画面优先）：无
        /// 可切线且页面无 video/iframe 时，撤掉
        /// 藏边框/铺满干预让官方页原样呈现并点
        /// 播放钮——藏27 误藏播放器容器是无画
        /// 面嫌疑之一。只在页内撤销不重载、不
        /// 多打官方请求；只试一次
        private func bareUnhideRetry(
            _ webView: WKWebView
        ) {
            guard !bareRetryTried, hasNativeHints
            else { return }
            bareRetryTried = true
            DiaryStore.shared.add(
                "内嵌网页播放无画面，裸开兜底撤"
                    + "藏边框干预先出画面 平台="
                    + (target?.accountId ?? ""))
            // 锁滚动一并撤（199 裸开撤干净）：
            // 官方页原样呈现要能滚到播放器
            webView.scrollView.isScrollEnabled = true
            webView.scrollView.bounces = true
            webView.evaluateJavaScript(
                "(function(){try{"
                    // 优先走 hints 脚本的逐项还原
                    // （199）：fixed/inset/z-index/
                    // 尺寸/背景/display/class 逐个
                    // 还原官方原值；脚本不在场才走
                    // 下面粗粒度清理兜底
                    + "if(window.__lvguoRestoreBare)"
                    + "window.__lvguoRestoreBare();"
                    + "window.__lvguoBare=1;"
                    + "['lvguo-fill-css',"
                    + "'lvguo-generic-fill']"
                    + ".forEach(function(id){"
                    + "var el=document"
                    + ".getElementById(id);"
                    + "if(el)el.remove();});"
                    // 粗粒度清理只在还原函数不在场
                    // 时做（199）：还原已逐项恢复
                    // 官方原值，再全页删 display/
                    // overflow 会误伤官方自己的隐藏
                    + "if(!window.__lvguoRestoreBare){"
                    + "document.querySelectorAll('*')"
                    + ".forEach(function(el){try{"
                    + "if(el.style"
                    + "&&el.style.display==='none')"
                    + "el.style.removeProperty"
                    + "('display');}catch(e){}});"
                    + "if(document.body){"
                    + "document.body.style"
                    + ".removeProperty('overflow');}"
                    + "document.documentElement.style"
                    + ".removeProperty('overflow');"
                    + "document.querySelectorAll('"
                    + "video,iframe,canvas,"
                    + "[class*=\"player\"],"
                    + "[class*=\"txp\"],"
                    + "[class*=\"iqp\"]')"
                    + ".forEach(function(el){try{"
                    + "['position','inset','z-index',"
                    + "'width','height','max-width',"
                    + "'max-height','transform',"
                    + "'margin','background']"
                    + ".forEach(function(pr){"
                    + "el.style.removeProperty(pr);});"
                    + "}catch(e){}});}"
                    + "var cands=document"
                    + ".querySelectorAll("
                    + "'.txp_btn_play,"
                    + "[class*=\"btn_play\"],"
                    + "[class*=\"play_btn\"],"
                    + "[class*=\"playBtn\"],"
                    + "[aria-label*=\"播放\"]');"
                    + "for(var i=0;i<cands.length;i++){"
                    + "var r=cands[i]"
                    + ".getBoundingClientRect();"
                    + "if(r.width>0&&r.height>0){"
                    + "try{cands[i].click();}"
                    + "catch(e){}break;}}"
                    + "}catch(e){}})()",
                completionHandler: nil)
        }

        /// 手动重试直达官方页（195）：待手动回退
        /// 置位时用户点重试/刷新即打开官方页，
        /// 绕过回退冷却（冷却只防自动反复打招
        /// 风控，不封死官方页）。不清除冷却账本：
        /// 下一集自动回退仍受门控，真播起来才
        /// 由 notePlaying 清。返回 true 表示已
        /// 接管本次刷新，调用方不再 reload 当前页
        func consumeManualFallback(
            _ webView: WKWebView
        ) -> Bool {
            // 多线路手动切线（198）：待手动时先
            // 切下一可播线（绕冷却），无线可切
            // 才走原页回退旧路
            if pendingManualFallback,
               tryNextLine(
                   webView, token: "noVideo",
                   reason: "用户手动重试",
                   manual: true)
                || tryNextLine(
                    webView, token: "trialSegment",
                    reason: "用户手动重试",
                    manual: true)
                || tryNextLine(
                    webView, token: "http>=400",
                    reason: "用户手动重试",
                    manual: true)
                || tryNextLine(
                    webView, token: "shortSegment",
                    reason: "用户手动重试",
                    manual: true) {
                return true
            }
            guard pendingManualFallback,
                  let fallback = fallbackURL,
                  !fallbackTried,
                  webView.url != fallback
            else { return false }
            pendingManualFallback = false
            fallbackTried = true
            watchdogToken += 1
            resetCapture()
            autoplayInjected = false
            noteLoadStarted()
            DiaryStore.shared.add(
                "内嵌网页播放：用户手动重试直达官方页 "
                    + "\(fallback.host ?? "?")"
                    + "\(fallback.path)"
                    + "（绕回退冷却，账本保留）")
            onError(nil)
            onLoading(true)
            onFallback()
            loadFallbackPage(webView, url: fallback)
            return true
        }

        /// 卡死看守（181 重写）：进度脚本无条件
        /// 装，playing 信号不再依赖 hints，无
        /// hints/需重登也启动看守。9 秒未播且有
        /// 回退路线切原页（需重登不切，用户可能
        /// 正在页内登录）；16 秒未播唤顶栏+提示
        /// 给出口；25 秒仍未播摆重试/继续等待，
        /// 不让用户对着黑屏干等。旧版无 hints
        /// 看守不启动、16 秒只记日记
        /// 首载（189）：爱优腾三平台先等源存档
        /// 会话注入网页库再加载，embed 首帧认
        /// VIP 最高清，不匿名开播试看 720P。注入
        /// 6 秒封顶（197 爱奇艺只播试看小段：
        /// 会话没注入完就加载等于匿名开播，官方
        /// 只发试看流；先保证认 VIP 播全段，
        /// 多等几秒比试看强），超时照常加载不卡
        /// 黑屏（注入
        /// 落地晚了下次进页生效）；需重登不等待，
        /// 页内登录入口立刻可见。看守从真加载
        /// 起算，不被注入等待吃掉 9 秒回退窗口
        private var initialLoadStarted = false
        func beginInitialLoad(
            _ webView: WKWebView,
            target: WebPlaybackTarget
        ) {
            guard !initialLoadStarted else { return }
            initialLoadStarted = true
            triedLineURLs.insert(
                target.url.absoluteString)
            if !target.lines.isEmpty {
                DiaryStore.shared.add(
                    "多线路聚合：共\(target.lines.count)线"
                        + " 可播"
                        + "\(target.lines.filter(\.playable).count)线"
                        + " 平台=" + target.accountId)
            }
            currentUserAgent = target.effectiveUserAgent
            webView.customUserAgent = currentUserAgent
            let needsSession = ["tencent", "iqiyi",
                                "youku"]
                .contains(target.accountId)
                && !target.needsRelogin
            guard needsSession else {
                noteLoadStarted()
                webView.load(URLRequest(url: target.url))
                return
            }
            DiaryStore.shared.add(
                "播放前注入会话：平台\(target.accountId)"
                    + " 路线\(target.route.isEmpty ? "主" : target.route)"
                    + "，注入完成再加载认VIP")
            let moduleId = target.moduleId
            let platform = target.accountId
            let loadURL = target.url
            Task { @MainActor [weak self, weak webView] in
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { @MainActor in
                        await SessionSyncCoordinator.shared
                            .preparePlaybackSession(
                                moduleId: moduleId,
                                platform: platform)
                    }
                    group.addTask {
                        try? await Task.sleep(
                            nanoseconds: 6_000_000_000)
                    }
                    await group.next()
                    group.cancelAll()
                }
                guard let self, let webView,
                      !self.dismantled else { return }
                self.noteLoadStarted()
                webView.load(URLRequest(url: loadURL))
            }
        }

        private static let stallProbeJS: String =
            "(function(){try{var vs=document"
            + ".querySelectorAll('video');var v=vs[0];"
            + "var btns=0;document.querySelectorAll("
            + "'[class*=\"btn_play\"],[class*=\"play_btn\"],"
            + "[class*=\"play-btn\"],[class*=\"playBtn\"]')"
            + ".forEach(function(el){var r=el"
            + ".getBoundingClientRect();"
            + "if(r.width>0&&r.height>0)btns++;});"
            + "return 'video='+vs.length"
            + "+' ready='+(v?v.readyState:-1)"
            + "+' paused='+(v?v.paused:'-')"
            + "+' dur='+(v&&isFinite(v.duration)"
            + "?Math.round(v.duration):-1)"
            + "+' playBtn='+btns+' iframe='+document"
            + ".querySelectorAll('iframe').length;"
            + "}catch(e){return 'probeErr';}})()"

        /// 空 video 判定 JS（203）：可见 video
        /// 全是空壳（ready=0/无时长/videoWidth=0/
        /// currentTime~0/无 buffered）才回 empty；
        /// 任一有数据回 has；大尺寸跨域 iframe
        /// 播放器读不到内层回 iframe 豁免不切；
        /// 密码框/异常回 skip。paused 不参与判定
        private static let emptyVideoProbeJS: String =
            "(function(){try{"
            + "if(document.querySelector("
            + "'input[type=\"password\"]'))"
            + "return 'skip|pwd';"
            + "var vids=[];"
            + "function collect(doc){try{"
            + "var vs=doc.querySelectorAll('video');"
            + "for(var i=0;i<vs.length;i++)"
            + "vids.push(vs[i]);}catch(e){}}"
            + "collect(document);"
            + "var frames=document"
            + ".querySelectorAll('iframe');"
            + "var crossBig=false;"
            + "var vw0=window.innerWidth||1;"
            + "var vh0=window.innerHeight||1;"
            + "for(var f=0;f<frames.length;f++){"
            + "var fr=frames[f];var r=fr"
            + ".getBoundingClientRect();"
            + "var big=r.width*r.height"
            + ">0.5*vw0*vh0;"
            + "try{if(fr.contentDocument)"
            + "collect(fr.contentDocument);"
            + "else if(big)crossBig=true;}"
            + "catch(e){if(big)crossBig=true;}}"
            + "var vis=[];"
            + "for(var i=0;i<vids.length;i++){"
            + "var v=vids[i];try{"
            + "var rc=v.getBoundingClientRect();"
            + "var st=getComputedStyle(v);"
            + "if(rc.width>40&&rc.height>40"
            + "&&st.display!=='none'"
            + "&&st.visibility!=='hidden')"
            + "vis.push(v);}catch(e){}}"
            + "if(!vis.length)"
            + "return 'none|f='+frames.length;"
            + "for(var j=0;j<vis.length;j++){"
            + "var x=vis[j];var buf=0;"
            + "try{buf=x.buffered?x.buffered.length:0;}"
            + "catch(e){}"
            + "var has=(x.readyState>=1"
            + "&&isFinite(x.duration)&&x.duration>0)"
            + "||x.readyState>=2||x.videoWidth>0"
            + "||x.currentTime>0.5||buf>0;"
            + "if(has)return 'has|ready='"
            + "+x.readyState+' dur='"
            + "+(isFinite(x.duration)"
            + "?Math.round(x.duration):-1)"
            + "+' vw='+x.videoWidth;}"
            + "for(var k=0;k<vis.length;k++){"
            + "if(vis[k].currentSrc"
            + "&&vis[k].networkState===2)"
            + "return 'loading|v='+vis.length"
            + "+' ready='+vis[k].readyState;}"
            + "if(crossBig)"
            + "return 'iframe|v='+vis.length;"
            + "var v0=vis[0];"
            + "return 'empty|v='+vis.length"
            + "+' ready='+v0.readyState+' dur='"
            + "+(isFinite(v0.duration)"
            + "?Math.round(v0.duration):-1)"
            + "+' vw='+v0.videoWidth+' ct='"
            + "+(v0.currentTime||0).toFixed(1)"
            + "+' net='+v0.networkState;"
            + "}catch(e){return 'skip|err';}})()"

        func noteLoadStarted() {
            // 裸开每页只试一次（199）：新线/回退/
            // 手动刷新是新页面，hints 干预重新
            // 在场，裸开资格随新加载重置
            bareRetryTried = false
            playingSeen = false
            stallNotified = false
            noVideoProbeDone = false
            stallErrorDone = false
            emptyVideoCandidate = false
            emptyVideoProbeDone = false
            emptyLoadingExtended = false
            loadStartedAt = Date()
            stallToken += 1
            let token: Int = stallToken
            // 看守装载留痕（202）：日记 #508 腾讯
            // 33 秒看守全程无记录，分不清没装/
            // 装了没触发。装载先记一笔，下轮对账
            DiaryStore.shared.add(
                "网页播放看守已装 平台="
                    + (target?.accountId ?? "")
                    + " 路线="
                    + (route.isEmpty ? "主" : route))
            // 192 去掉 9 秒未播自动回退官方页：
            // embed 慢启动/广告/缓冲 9 秒未播不是
            // 被拦证据，自动再打一次官方页等于同
            // 集双倍请求自己招风控（日记 #490 优
            // 酷一分钟三载后跳 punish 验证页）。
            // 自动回退只留确定失败：导航失败/
            // HTTP>=400/官方错误页，且受 10 分钟
            // 冷却门控（见 tryFallback）；195 起
            // 加载完无视频元素也不自动回退，只摆
            // 手动重试（冷却/无视频都不封官方页）
            // 无画面切线探针（198 多线路）：8 秒
            // 仍未播且页面无 video/iframe/密码框
            // = 当前线没出画面，切下一可播线串行
            // 试（腾讯 page 无 video 优先出画面）；
            // 有 video 只等不切（广告/缓冲不误切，
            // 优酷能播线不玩坏）；无线可切裸开兜底
            scheduleNoVideoProbe(token: token)
            scheduleStallProbe(token: token)
            scheduleStallError(token: token)
            scheduleWatchdogBackup(token: token)
            // 空 video 双探（203）：8 秒探针只看
            // 元素可见性，可见空壳（ready=0 无
            // 时长）被误判有画面、爱奇艺 www 页
            // 白等不切 lite。12 秒候选+16 秒落
            // 锤，16 秒连元数据都没到才切下一线
            scheduleEmptyVideoProbe(
                token: token, delay: 12, confirm: false)
            scheduleEmptyVideoProbe(
                token: token, delay: 16, confirm: true)
        }

        /// 看守周期兜底（202）：三档一次性定时器
        /// 任一因令牌被顶/协调器弱引用失效/主队
        /// 列延迟没触发时，每 4 秒对账补触发，
        /// 44 秒封顶。强引用协调器到兜底结束，
        /// 拆除后只停不摆错误。腾讯不出画面时
        /// 8 秒切线/裸开、16 秒探针、25 秒重试
        /// 出口必达其一，不再全程沉默
        private func scheduleWatchdogBackup(token: Int) {
            DispatchQueue.main.asyncAfter(
                deadline: DispatchTime.now() + 4
            ) { [self] in
                guard token == stallToken,
                      !dismantled, !playingSeen
                else { return }
                let age = Date()
                    .timeIntervalSince(loadStartedAt)
                if age >= 9, !noVideoProbeDone {
                    DiaryStore.shared.add(
                        "网页播放看守兜底补触发无画面探针"
                            + " 平台="
                            + (target?.accountId ?? ""))
                    fireNoVideoProbe(token: token)
                }
                if age >= 17, !stallNotified {
                    fireStallProbe(token: token)
                }
                if age >= 17, !emptyVideoProbeDone {
                    fireEmptyVideoProbe(
                        token: token, confirm: true)
                }
                if age >= 26, !stallErrorDone {
                    fireStallError(token: token)
                }
                if age < 44 {
                    scheduleWatchdogBackup(token: token)
                }
            }
        }

        private func scheduleNoVideoProbe(token: Int) {
            // 强引用到触发（202）：弱引用协调器被
            // SwiftUI 重建释放时看守静默失效
            DispatchQueue.main.asyncAfter(
                deadline: DispatchTime.now() + 8
            ) { [self] in
                fireNoVideoProbe(token: token)
            }
        }

        private func fireNoVideoProbe(token: Int) {
            guard token == stallToken,
                  !playingSeen, !dismantled,
                  !noVideoProbeDone
            else { return }
            noVideoProbeDone = true
            guard !needsRelogin,
                  let webView
            else {
                DiaryStore.shared.add(
                    "网页播放无画面探针跳过 平台="
                        + (target?.accountId ?? "")
                        + (needsRelogin
                           ? " 需重登" : " 无webView"))
                return
            }
                // 201 腾讯/爱奇艺播放器出不来：有
                // video/iframe 但不可见（0 尺寸/被
                // 藏）也算无画面，旧版只查存在就放
                // 过，裸开/切线永远不触发、黑屏干等
            webView.evaluateJavaScript(
                "(function(){try{"
                    + "if(document.querySelector("
                        + "'input[type=\"password\"]'))"
                        + "return true;"
                        + "var els=document"
                        + ".querySelectorAll('video,iframe');"
                        + "for(var i=0;i<els.length;i++){"
                        + "var r=els[i]"
                        + ".getBoundingClientRect();"
                        + "var st=getComputedStyle(els[i]);"
                        + "if(r.width>40&&r.height>40"
                        + "&&st.display!=='none'"
                        + "&&st.visibility!=='hidden')"
                        + "return true;}"
                        + "return false;}catch(e){"
                        + "return true;}})()"
            ) { [weak self] result, _ in
                guard let self,
                      token == self.stallToken,
                      !self.playingSeen
                else { return }
                // 判定留痕（203）：旧版判有画面静默
                // 放行，日记分不清没探还是探了放行；
                // 空壳有画面假阳性靠空 video 双探
                DiaryStore.shared.add(
                    "无画面探针判定="
                        + ((result as? Bool) == false
                           ? "无画面" : "有可见元素")
                        + " 平台="
                        + (self.target?.accountId ?? ""))
                guard (result as? Bool) == false
                else { return }
                if self.tryNextLine(
                    webView, token: "noVideo",
                    reason: "当前线无画面") {
                    return
                }
                self.bareUnhideRetry(webView)
                    // 裸开后仍无画面时手动重试要有
                    // 出口（201）：置待手动，点重试
                    // 切线/直达官方页，不 reload
                    // 同一黑屏页
                self.pendingManualFallback = true
            }
        }

        private func scheduleEmptyVideoProbe(
            token: Int, delay: Double, confirm: Bool
        ) {
            DispatchQueue.main.asyncAfter(
                deadline: DispatchTime.now() + delay
            ) { [self] in
                fireEmptyVideoProbe(
                    token: token, confirm: confirm)
            }
        }

        /// 空 video 切线（203 爱奇艺 www 页
        /// video=1 ready=0 dur=-1）：12 秒首探
        /// 命中空壳只记候选，16 秒复探仍全空
        /// 判无画面切下一线（lite 至少能播）；
        /// 候选没记上（晚挂载/定时器漏档）复探
        /// 命中先记候选再延 4 秒落锤，不误切
        /// 刚挂载还在拉元数据的 video
        private func fireEmptyVideoProbe(
            token: Int, confirm: Bool
        ) {
            guard token == stallToken,
                  !playingSeen, !dismantled,
                  !emptyVideoProbeDone,
                  !needsRelogin, let webView
            else { return }
            webView.evaluateJavaScript(
                Self.emptyVideoProbeJS
            ) { [weak self] (result: Any?, _: Error?) in
                guard let self,
                      token == self.stallToken,
                      !self.playingSeen,
                      !self.dismantled,
                      !self.emptyVideoProbeDone,
                      !self.capturePublished,
                      let text = result as? String
                else { return }
                let verdict = text
                    .split(separator: "|")
                    .first.map(String.init) ?? ""
                let platform =
                    self.target?.accountId ?? ""
                // 拉流中空壳（203 核验 P1）：慢缓冲/
                // VIP 校验慢时 16 秒落锤会误切全段
                // 线，延 8 秒一次，仍空才切；卡死
                // 拉流 networkState 同样是 2，只延
                // 一次不无限等
                if verdict == "loading", confirm,
                   self.emptyVideoCandidate,
                   !self.emptyLoadingExtended {
                    self.emptyLoadingExtended = true
                    DiaryStore.shared.add(
                        "空video拉流中延8秒 "
                            + "\(String(text.prefix(80)))"
                            + " 平台=\(platform)")
                    self.scheduleEmptyVideoProbe(
                        token: token, delay: 8,
                        confirm: true)
                    return
                }
                guard verdict == "empty"
                        || verdict == "loading"
                else {
                    if confirm {
                        self.emptyVideoProbeDone = true
                    }
                    if self.emptyVideoCandidate
                        || confirm {
                        DiaryStore.shared.add(
                            "空video探针判定=\(verdict) "
                                + "\(String(text.prefix(80)))"
                                + " 平台=\(platform)"
                                + " 不切线")
                    }
                    self.emptyVideoCandidate = false
                    return
                }
                if !confirm {
                    self.emptyVideoCandidate = true
                    DiaryStore.shared.add(
                        "空video候选 "
                            + "\(String(text.prefix(80)))"
                            + " 平台=\(platform)"
                            + " 16秒复探仍空切下一线")
                    return
                }
                if !self.emptyVideoCandidate {
                    self.emptyVideoCandidate = true
                    DiaryStore.shared.add(
                        "空video复探命中无候选账 "
                            + "\(String(text.prefix(80)))"
                            + " 平台=\(platform)"
                            + " 延4秒再落锤")
                    self.scheduleEmptyVideoProbe(
                        token: token, delay: 4,
                        confirm: true)
                    return
                }
                self.emptyVideoProbeDone = true
                DiaryStore.shared.add(
                    "空video确认无画面 "
                        + "\(String(text.prefix(80)))"
                        + " 平台=\(platform) 切下一线")
                if self.tryNextLine(
                    webView, token: "noVideo",
                    reason: "当前线空video无画面") {
                    return
                }
                self.bareUnhideRetry(webView)
                self.pendingManualFallback = true
            }
        }

        private func scheduleStallProbe(token: Int) {
            DispatchQueue.main.asyncAfter(
                deadline: DispatchTime.now() + 16
            ) { [self] in
                fireStallProbe(token: token)
            }
        }

        private func fireStallProbe(token: Int) {
            guard token == stallToken,
                  !playingSeen, !dismantled,
                  !stallNotified
            else { return }
            stallNotified = true
            DiaryStore.shared.add(
                "内嵌网页播放16秒未开始播放，"
                    + "唤出顶栏给刷新/官方App出口")
            onLoading(false)
            onStalled()
                // 卡点探针（197）：只记结构计数，
                // 不读页面文案/不回传内容——video
                // 几个、readyState、paused、播放
                // 钮可见几个、iframe 几个。腾讯
                // 不播时分得清无 video 没点起来、
                // 有 video 没数据、还是被藏边框
                // 藏掉，下轮不用猜
            let probeJS: String = Self.stallProbeJS
            webView?.evaluateJavaScript(
                probeJS
            ) { [weak self] (result: Any?, _: Error?) in
                guard let self,
                      token == self.stallToken,
                      let text = result as? String
                else { return }
                let platform: String =
                    self.target?.accountId ?? ""
                let routeName: String =
                    self.route.isEmpty ? "主" : self.route
                DiaryStore.shared.add(
                    "内嵌网页播放卡点探针：\(String(text.prefix(120))) 平台=\(platform) 路线=\(routeName)")
            }
        }

        private func scheduleStallError(token: Int) {
            DispatchQueue.main.asyncAfter(
                deadline: DispatchTime.now() + 25
            ) { [self] in
                fireStallError(token: token)
            }
        }

        private func fireStallError(token: Int) {
            guard token == stallToken,
                  !playingSeen, !dismantled,
                  !stallErrorDone
            else { return }
            stallErrorDone = true
            guard !needsRelogin else { return }
            DiaryStore.shared.add(
                "内嵌网页播放25秒未开始播放，"
                    + "摆重试/继续等待")
            onLoading(false)
            onError(
                "页面长时间没有开始播放，"
                    + "可重试或继续等待。")
        }

        init(onLoading: @escaping (Bool) -> Void,
             onError: @escaping (String?) -> Void) {
            self.onLoading = onLoading
            self.onError = onError
        }

        /// 主框架导航域名收束（181）：只放行目标/
        /// 回退主机、本平台域、本平台 cookie 域
        /// 与常见登录域；广告/劫持跳转到陌生域
        /// 拦下留页内。子 frame 不收束（播放器/
        /// CDN iframe 域杂，拦了播不了），只拦
        /// 非 http(s) scheme 拉起外部 App。平台
        /// 域按当前账号收窄（cookie 隔离）：旧版
        /// 三家全放行+源声明 cookie 域照单全收，
        /// 腾讯页能主框架跳爱奇艺带会话串台
        private func mainFrameHostAllowed(
            _ host: String?
        ) -> Bool {
            guard let host = host?.lowercased(),
                  !host.isEmpty else { return false }
            var suffixes: [String] = []
            suffixes += ["alipay.com", "apple.com"]
            if let target {
                suffixes += WebStreamCapture.domains(
                    for: target.accountId)
                if let targetHost = target.url.host {
                    suffixes.append(targetHost.lowercased())
                }
                if let fallbackHost = target.fallbackURL?.host {
                    suffixes.append(fallbackHost.lowercased())
                }
                // 三平台只认与本平台求交后的声明
                // 域；通用单账号源声明域照认（无
                // 串平台问题，登录常跨域）
                if WebStreamCapture.domains(
                    for: target.accountId).isEmpty {
                    suffixes += target.cookieDomains.map {
                        $0.lowercased()
                            .trimmingCharacters(
                                in: CharacterSet(
                                    charactersIn: "."))
                    }
                } else {
                    suffixes += WebStreamCapture
                        .scopedCookieDomains(
                            target.cookieDomains,
                            accountId: target.accountId,
                            declaredOnly: true)
                }
                // 通用源（非三平台）：目标主机同注册
                // 域子站放行（登录/播放常跨子域），
                // 陌生域仍拦
                if !["tencent", "iqiyi", "youku"]
                    .contains(target.accountId),
                   let targetHost = target.url.host {
                    let labels = targetHost.lowercased()
                        .split(separator: ".")
                    if labels.count >= 2 {
                        suffixes.append(
                            labels.suffix(2)
                                .joined(separator: "."))
                    }
                }
            }
            return suffixes.contains {
                !$0.isEmpty
                    && (host == $0
                        || host.hasSuffix("." + $0))
            }
        }

        /// 页面内导航：scheme 只放行 http/https，
        /// 主框架再过域名收束；官方页拉起官方
        /// App 的自定义 scheme 一律拦下留在内嵌
        /// 页，用户想去官方 App 点顶部按钮
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let url = navigationAction.request.url
            let scheme = url?.scheme?.lowercased() ?? ""
            if scheme == "about" || scheme == "data"
                || scheme == "blob" {
                decisionHandler(.allow)
                return
            }
            if scheme == "http" || scheme == "https" {
                let isMainFrame = navigationAction
                    .targetFrame?.isMainFrame ?? true
                // 官方风控验证页（192 日记 #490 优酷
                // _____tmd_____/punish）：识别即停，
                // 不加载验证页、不再自动回退反复打，
                // 记 30 分钟冷却摆手动出口
                if isMainFrame, let url,
                   url.path.contains("_____tmd_____")
                    || url.path.contains("/punish") {
                    handlePunish(host: url.host)
                    decisionHandler(.cancel)
                    return
                }
                // 201 爱奇艺跳注册页：非用户点击
                // 主框架跳 passport/register/login
                // 且宿主不认为需重登 = 会话没认/
                // 当前线失败，不停在注册页干等。
                // 取消跳转切下一线；无线可切摆手
                // 动重试（重进页重注会话），不黑屏
                if isMainFrame, let url,
                   !needsRelogin, !playingSeen,
                   navigationAction.navigationType
                       != .linkActivated,
                   ["tencent", "iqiyi", "youku"]
                       .contains(target?.accountId ?? ""),
                   url.path.lowercased().contains(
                       "register")
                       || url.path.lowercased()
                           .contains("passport")
                       || (url.host?.lowercased()
                               .contains("passport")
                           ?? false) {
                    DiaryStore.shared.add(
                        "内嵌网页播放：跳注册/登录页"
                            + "判当前线失败切线 平台="
                            + (target?.accountId ?? ""))
                    if !tryNextLine(
                        webView,
                        token: "trialSegment",
                        reason: "跳注册页") {
                        pendingManualFallback = true
                        onLoading(false)
                        onStalled()
                        onError(
                            "官方未认登录状态，"
                                + "点重试重新进入，"
                                + "或打开官方 App。")
                    }
                    decisionHandler(.cancel)
                    return
                }
                if isMainFrame,
                   !mainFrameHostAllowed(url?.host) {
                    if !blockedSchemeLogged {
                        blockedSchemeLogged = true
                        DiaryStore.shared.add(
                            "内嵌网页播放：拦下主框架跳陌生域"
                                + "（\(url?.host ?? "?")），"
                                + "留在页内播放")
                        onBlockedScheme()
                    }
                    decisionHandler(.cancel)
                    return
                }
                decisionHandler(.allow)
                return
            }
            if !blockedSchemeLogged {
                blockedSchemeLogged = true
                DiaryStore.shared.add(
                    "内嵌网页播放：拦下页面拉起外部 App"
                        + "（scheme=\(scheme)），留在页内播放")
                // 只轻提示一次，不反复打扰播放
                onBlockedScheme()
            }
            decisionHandler(.cancel)
        }

        /// 回退冷却账本（192）：同模块+平台 10 分
        /// 钟内只自动回退官方页一次，跨集/跨进页
        /// 生效（落盘）；命中官方 punish 验证页记
        /// 30 分钟。冷却内不再自动打官方页，摆手
        /// 动重试出口，用户点重试才再打
        private var fallbackCooldownKey: String {
            (target?.moduleId ?? "") + "|"
                + (target?.accountId ?? route)
        }

        private func fallbackCoolingDown() -> Bool {
            let dict = UserDefaults.standard.dictionary(
                forKey: "webFallbackCooldown")
                as? [String: Double] ?? [:]
            guard let until = dict[fallbackCooldownKey]
            else { return false }
            return Date().timeIntervalSince1970 < until
        }

        private func markFallbackCooldown(
            seconds: TimeInterval
        ) {
            var dict = UserDefaults.standard.dictionary(
                forKey: "webFallbackCooldown")
                as? [String: Double] ?? [:]
            dict[fallbackCooldownKey] = Date()
                .timeIntervalSince1970 + seconds
            UserDefaults.standard.set(
                dict, forKey: "webFallbackCooldown")
        }

        /// 命中官方风控验证页（192/195）：停打、
        /// 记 30 分钟自动冷却，但不封死官方页——
        /// 置待手动回退，用户点重试可直达官方页，
        /// 自动路径绝不再打
        private func handlePunish(host: String?) {
            markFallbackCooldown(seconds: 1800)
            if fallbackURL != nil, !fallbackTried {
                pendingManualFallback = true
            }
            DiaryStore.shared.add(
                "内嵌网页播放：命中官方风控验证页"
                    + "（\(host ?? "?")），"
                    + "暂停自动重试 30 分钟，"
                    + "手动重试可直达官方页")
            onLoading(false)
            onStalled()
            onError(
                "官方验证拦截，已暂停自动重试，"
                    + "点重试打开官方页面，"
                    + "或稍后重试/打开官方 App。")
        }

        /// 主路线失败自动回退原官方播放页：导航
        /// 失败、主框架 HTTP>=400、官方错误页时
        /// 触发；只一次，回退页失败不再跳；192
        /// 跨进页冷却防反复打官方招风控，195
        /// 冷却只拦自动、手动重试直达官方页。
        /// embed 加载完无视频元素不再自动回退
        /// （195，见 didFinish 空白看守）
        @discardableResult
        private func tryFallback(
            _ webView: WKWebView, reason: String,
            fromWatchdog: Bool = false
        ) -> Bool {
            // 多线路优先（198）：HTTP/导航失败先
            // 按线路表切下一可播线，无线才原页回退
            if reason.hasPrefix("HTTP")
                || reason.contains("加载失败")
                || reason.contains("错误页") {
                if tryNextLine(
                    webView, token: "http>=400",
                    reason: reason) {
                    return true
                }
            }
            guard let fallback = fallbackURL,
                  !fallbackTried,
                  fromWatchdog || !mainRouteFinished,
                  webView.url != fallback
            else { return false }
            if fallbackCoolingDown() {
                // 195 冷却只拦自动回退，不封死官方
                // 页：置待手动回退，用户点重试直达
                pendingManualFallback = true
                DiaryStore.shared.add(
                    "内嵌网页播放：\(route.isEmpty ? "主" : route)"
                        + "路线\(reason)，回退冷却中不自动"
                        + "打官方页，手动重试可直达")
                onLoading(false)
                onStalled()
                onError(
                    "官方页面暂时不可用，点重试打开"
                        + "官方页面，或稍后重试/"
                        + "打开官方 App。")
                return false
            }
            fallbackTried = true
            pendingManualFallback = false
            markFallbackCooldown(seconds: 600)
            watchdogToken += 1
            resetCapture()
            autoplayInjected = false
            // 切页前停声防双声（181）
            stopAllMedia(in: webView)
            noteLoadStarted()
            DiaryStore.shared.add(
                "内嵌网页播放：\(route.isEmpty ? "主" : route)"
                    + "路线\(reason)，回退原官方播放页 "
                    + "\(fallback.host ?? "?")"
                    + "\(fallback.path)")
            onError(nil)
            onLoading(true)
            onFallback()
            loadFallbackPage(webView, url: fallback)
            return true
        }

        /// 主框架 HTTP 错误（embed 404/403 被拦）：
        /// WKNavigation 不算失败、会摆官方错误页，
        /// 这里拦下改走原页回退；子资源不看
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            // 重定向落 punish 验证页（192）：响应
            // 阶段拦下停打，记 30 分钟冷却
            if navigationResponse.isForMainFrame,
               let respURL = navigationResponse.response.url,
               respURL.path.contains("_____tmd_____")
                || respURL.path.contains("/punish") {
                handlePunish(host: respURL.host)
                decisionHandler(.cancel)
                return
            }
            if navigationResponse.isForMainFrame,
               let http = navigationResponse.response
                   as? HTTPURLResponse,
               http.statusCode >= 400,
               (fallbackURL != nil && !fallbackTried
                   && http.url != fallbackURL
                   && webView.url != fallbackURL)
                   || (target?.lines.contains {
                       $0.playable
                           && !triedLineURLs.contains(
                               $0.url.absoluteString)
                   } ?? false) {
                decisionHandler(.cancel)
                tryFallback(
                    webView,
                    reason: "HTTP \(http.statusCode)")
                return
            }
            decisionHandler(.allow)
        }

        /// target=_blank 新窗在当前页打开，不丢页
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https",
               mainFrameHostAllowed(url.host) {
                if target?.accountId == "iqiyi",
                   url.host?.contains("iqiyi.com") == true {
                    currentUserAgent =
                        ModuleHostBridge.defaultUserAgent
                    webView.customUserAgent =
                        currentUserAgent
                }
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            didStartProvisionalNavigation navigation: WKNavigation!
        ) {
            onLoading(true)
        }

        /// 切线 hints 纠正（199）：切线/回退后
        /// 页面可能重定向改址，JS 线路表匹配
        /// 不上仍按初始线判定（embed→page 还
        /// 按 embed 安全模式）。宿主按切线状态
        /// 经 __lvguoSetLine 纠正 route/
        /// borderless，JS 随即重跑 applyCSS/
        /// tryPlay；仍在主线不干预
        private func applyHintsLineState(
            _ webView: WKWebView,
            retry: Bool = false
        ) {
            guard hasNativeHints,
                  let lineRoute = hintsLineRoute,
                  // route 白名单再验（199 核验）：
                  // 拼 JS 前只认三值，来源变化不破
                  ["embed", "lite", "page"]
                      .contains(lineRoute),
                  // 页内导航到平台外页面不强制旧
                  // 线判定（199 核验 P2）
                  let host = webView.url?.host?
                      .lowercased(),
                  WebStreamCapture.domains(
                      for: target?.accountId ?? "")
                      .contains(where: {
                          host == $0
                              || host.hasSuffix(
                                  "." + $0)
                      })
            else { return }
            let borderless = lineRoute == "embed"
            webView.evaluateJavaScript(
                "if(window.__lvguoSetLine)"
                    + "window.__lvguoSetLine('"
                    + lineRoute + "',"
                    + (borderless ? "true" : "false")
                    + ");",
                completionHandler: nil)
            // 延迟重试一次（199 核验 P1）：
            // didCommit 时 user script 可能未
            // 定义 SetLine、SPA 晚挂载也要对账；
            // 线状态已变/已拆除不重试
            if retry {
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 1.2
                ) { [weak self, weak webView] in
                    guard let self, let webView,
                          !self.dismantled,
                          self.hintsLineRoute
                              == lineRoute
                    else { return }
                    self.applyHintsLineState(webView)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            didCommit navigation: WKNavigation!
        ) {
            applyHintsLineState(webView)
        }

        func webView(
            _ webView: WKWebView,
            didFinish navigation: WKNavigation!
        ) {
            applyHintsLineState(webView, retry: true)
            onLoading(false)
            onError(nil)
            DiaryStore.shared.add(
                "内嵌网页播放页加载完成："
                    + "\(webView.url?.host ?? "?")"
                    + "\(webView.url?.path ?? "")")
            // 看守补装（202 腾讯不出画面）：页面
            // 加载完成却未播、且本轮看守已过期
            // （装载距今 >44 秒兜底已收工或从未
            // 装过），重新装一轮看守。SPA 页内
            // 跳转 didFinish 且看守在跑时不重装，
            // 不把 8/16/25 秒窗口无限推后
            if !playingSeen, !dismantled,
               Date().timeIntervalSince(loadStartedAt)
                   > 44 {
                DiaryStore.shared.add(
                    "网页播放看守补装 平台="
                        + (target?.accountId ?? ""))
                noteLoadStarted()
            }
            // 自动播放兜底只注入一次：SPA 多次
            // didFinish 叠 interval 会把用户暂停又
            // 抢播起来
            // 有 nativeHints 时播放由 hints 脚本管
            // （含用户暂停守卫），旧兜底不再叠加抢播
            // 官方错误页探针（181）：HTTP 200 的
            // 错误页 didFinish 算「加载完成」，旧版
            // 就此收工黑屏/白页无出口。2.5 秒后仍
            // 未播、无 video/iframe/密码框且正文
            // 命中错误文案才判错误页：有回退切原
            // 页，无回退唤顶栏+摆重试。登录/付费
            // 墙有密码框或无错误文案，不误判
            if !playingSeen, !needsRelogin {
                let probeToken = stallToken
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 2.5
                ) { [weak self, weak webView] in
                    guard let self, let webView,
                          probeToken == self.stallToken,
                          !self.playingSeen
                    else { return }
                    webView.evaluateJavaScript(
                        "(function(){"
                            + "if(document.querySelector("
                            + "'video,iframe,"
                            + "input[type=\"password\"]'))"
                            + "return 'ok';"
                            + "var t=((document.title||'')+' '"
                            + "+((document.body&&"
                            + "document.body.innerText)||''))"
                            + ".slice(0,2000);"
                            + "return /(404|403|页面不存在|"
                            + "访问受限|系统繁忙|播放失败|"
                            + "视频不存在|内容已下线|"
                            + "error|not found)/i.test(t)"
                            + "?'error':'ok';})()"
                    ) { result, _ in
                        guard probeToken == self.stallToken,
                              !self.playingSeen,
                              (result as? String) == "error"
                        else { return }
                        DiaryStore.shared.add(
                            "内嵌网页播放命中官方错误页，"
                                + "走回退/重试出口")
                        if self.tryFallback(
                            webView, reason: "官方错误页",
                            fromWatchdog: true) {
                            return
                        }
                        self.onStalled()
                        self.onError(
                            "官方页面返回错误，"
                                + "可重试或打开官方 App。")
                    }
                }
            }
            // embed/lite 空白看守（195 改口径）：
            // 加载完 15 秒仍无 video 元素不再自动
            // 回退官方页——无视频可能是慢启动/广告/
            // 播放器晚挂载，自动再打一次官方页等于
            // 同集双倍请求自己招风控（优酷 punish
            // 就是这么招来的）。只置待手动回退摆
            // 重试/继续等待，用户点重试才直达官方
            // 页。需重登时不看守（用户可能正在页
            // 内登录，不能中途摆错误盖登录页）
            if fallbackURL != nil, !fallbackTried,
               !mainRouteFinished, !needsRelogin,
               route == "embed" || route == "lite" {
                watchdogToken += 1
                let token = watchdogToken
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 15) { [weak self, weak webView] in
                    guard let self, let webView,
                          token == self.watchdogToken,
                          !self.fallbackTried,
                          !self.playingSeen
                    else { return }
                    // video 在嵌套 iframe 里也算有
                    // 播放器；密码框在场是登录页，
                    // 用户可能正在输入，绝不打扰
                    webView.evaluateJavaScript(
                        "!!document.querySelector("
                            + "'video,iframe,"
                            + "input[type=\"password\"]')"
                    ) { result, _ in
                        guard token == self.watchdogToken,
                              !self.fallbackTried,
                              !self.playingSeen,
                              (result as? Bool) == false
                        else { return }
                        self.pendingManualFallback = true
                        DiaryStore.shared.add(
                            "内嵌网页播放：\(self.route)"
                                + "路线加载后无视频元素，"
                                + "不自动回退招风控，"
                                + "摆手动重试直达官方页")
                        self.onLoading(false)
                        self.onStalled()
                        self.onError(
                            "播放器长时间没有出现，"
                                + "点重试打开官方页面，"
                                + "或继续等待。")
                    }
                }
            }
            if !fallbackTried {
                mainRouteFinished = true
            }
            // 196 回退官方页自动播：有 hints 时旧版
            // 只靠 hints 脚本，官方页重定向/选择器
            // 全 miss 就黑屏等点。回退页额外注入
            // 通用补播，截流照常等主流
            // 197 腾讯 page 主路线同理：官方页就
            // 是主路线、没走回退，旧门控
            // （!hasNativeHints||fallbackTried）
            // 把通用补播挡死，只剩 hints 一条路，
            // 选择器 miss 即黑屏。page/无路线官方
            // 页放行通用补播双路承接；embed/lite
            // 有 hints 不叠加（优酷 embed 能播、
            // 爱奇艺 lite 能播小段，不扰动现行
            // 路线，先保证能播）
            guard !needsRelogin,
                  !autoplayInjected,
                  !hasNativeHints || fallbackTried
                    || (route != "embed"
                        && route != "lite")
            else { return }
            autoplayInjected = true
            // 自动播放兜底：官方页播放器就绪后补
            // play（已在播则无害），无 video 时点
            // 通用播放钮（腾讯官方页点了才创建
            // video），同源 iframe 内 video 一并
            // 找；用户暂停即停不抢播，20 秒封顶
            let script = """
            (function(){var n=0,was=false,clicks=0;\
            var stopped=false,seen=false;\
            document.addEventListener('pause',\
            function(e){var v=e.target;\
            if(was||(v&&v.currentTime>0))\
            stopped=true;},true);\
            function bestVideo(){\
            var best=null,area=-1;\
            function scan(doc){try{\
            doc.querySelectorAll('video')\
            .forEach(function(v){\
            var r=v.getBoundingClientRect();\
            var a=r.width*r.height;\
            if(a>area){area=a;best=v;}});\
            }catch(e){}}\
            scan(document);\
            if(!best){document\
            .querySelectorAll('iframe')\
            .forEach(function(fr){try{\
            if(fr.contentDocument)\
            scan(fr.contentDocument);\
            }catch(e){}});}\
            return best;}\
            var t=setInterval(function(){\
            if(stopped){clearInterval(t);return;}\
            if(++n>40){clearInterval(t);return;}\
            if(/login|passport|pay/.test(\
            location.pathname)\
            ||document.querySelector(\
            'input[type="password"]')){\
            clearInterval(t);return;}\
            var best=bestVideo();\
            if(!best){\
            if(!window.__lvguoNativeHints\
            &&clicks<6&&n%3===1){\
            var cands=document.querySelectorAll(\
            '.txp_btn_play,[class*="btn_play"],'\
            +'[class*="play_btn"],'\
            +'[class*="play-btn"],'\
            +'[class*="playBtn"],'\
            +'[aria-label*="播放"]');\
            for(var i=0;i<cands.length;i++){\
            var el=cands[i];\
            var r=el.getBoundingClientRect();\
            var tx=((el.textContent||'')\
            .slice(0,60))+' '\
            +String(el.getAttribute\
            &&el.getAttribute('aria-label')||'')\
            +' '+String(el.getAttribute\
            &&el.getAttribute('title')||'');\
            var st=getComputedStyle(el);\
            if(r.width>0&&r.height>0\
            &&r.width<=420&&r.height<=420\
            &&st.display!=='none'\
            &&st.visibility!=='hidden'\
            &&!/开通|登录|试看|会员|打开App|下载/\
            .test(tx)){\
            clicks++;try{el.click();}catch(e){}\
            break;}}}\
            return;}\
            if(!seen){seen=true;\
            if(best.paused&&best.currentTime>1){\
            clearInterval(t);return;}}\
            if(!best.paused&&!best.ended){was=true;}\
            if(was&&best.paused){\
            clearInterval(t);return;}\
            try{var p=best.play();\
            if(p&&p.catch){p.catch(function(){});}}\
            catch(e){}},500);})();
            """
            webView.evaluateJavaScript(
                script, completionHandler: nil)
        }

        /// WebContent 进程终止兜底（191 日记
        /// #487）：记日记留痕，有原页回退切原
        /// 页，没有重载一次；只恢复一次防循环。
        /// 注：#487 是 UI 进程 EXC_BREAKPOINT
        /// 整应用重启，此回调未必能接住，主修
        /// 在 embed 安全模式去高危干预
        func webViewWebContentProcessDidTerminate(
            _ webView: WKWebView
        ) {
            DiaryStore.shared.add(
                "内嵌网页播放 WebContent 进程终止，"
                    + "路线\(route.isEmpty ? "主" : route)"
                    + " 平台=\(target?.accountId ?? "")")
            guard !contentProcessRecovered,
                  !dismantled else {
                onLoading(false)
                onStalled()
                onError("官方播放页异常退出，可重试或打开官方 App。")
                return
            }
            contentProcessRecovered = true
            if tryFallback(
                webView, reason: "WebContent进程终止",
                fromWatchdog: true) {
                return
            }
            resetCapture()
            noteLoadStarted()
            onError(nil)
            onLoading(true)
            if webView.url != nil {
                webView.reload()
            } else if let target {
                webView.load(URLRequest(url: target.url))
            }
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            // 帧框加载已中断（195 腾讯截图）：cancelled
            // 是导航被新导航/拦截取代，不是真失败，
            // 不摆错误页、不自动回退打官方页；真卡住
            // 由 16/25 秒看守给出口（与 provisional
            // 同口径，旧版只 provisional 认 cancelled）
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain,
               nsError.code == NSURLErrorCancelled {
                DiaryStore.shared.add(
                    "内嵌网页播放页加载中断（cancelled），"
                        + "不判失败不回退")
                return
            }
            if tryFallback(webView, reason: "加载失败") {
                return
            }
            onLoading(false)
            onError(error.localizedDescription)
            DiaryStore.shared.add(
                "内嵌网页播放页加载失败："
                    + error.localizedDescription)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            // 被拦的深链跳转也会走到这里（cancelled），
            // 不是真失败，不摆错误页
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain,
               nsError.code == NSURLErrorCancelled {
                return
            }
            if tryFallback(webView, reason: "初始加载失败") {
                return
            }
            onLoading(false)
            onError(error.localizedDescription)
            DiaryStore.shared.add(
                "内嵌网页播放页加载失败（初始）："
                    + error.localizedDescription)
        }
    }
}
