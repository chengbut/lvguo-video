import Foundation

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
