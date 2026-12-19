import Foundation

/// nativeHints 注入脚本（爱优腾 1.0.3）：整包
/// hints 经 JSON 编码传参（选择器不拼进 JS 字符串，
/// 防模块输入跳出脚本）；CSS 每条选择器独立成规则，
/// 一条失效不拖垮整表；JS 逐个 try 容错，选不到
/// 不报错。只在目标站/cookie 域名内生效，跳去
/// 其他域名不注入。用户主动暂停后不再抢播
/// 207：模板拆 WebNativeHintsTemplate 分片，
/// 本文件只留组装；make/inject 拆小函数、
/// 显式类型、零字符串插值，防 type-check 超时
enum WebNativeHintsScript {

    static func make(
        target: WebPlaybackTarget,
        hints: WebNativeHints
    ) -> String? {
        let payload: [String: Any] = makePayload(
            target: target, hints: hints)
        guard let json: String = jsonString(payload)
        else { return nil }
        return Self.hintsTemplate.replacingOccurrences(
            of: "__HINTS_JSON__", with: json)
    }

    /// allowedHosts：target/fallback 主机+本平台
    /// 官方根域（196 回退跨子域重定向）+多线路
    /// 主机（199 切线后继续生效）；JS 侧仍只认
    /// 本平台域不串台，登录/付费页守卫挡铺满
    private static func allowedHosts(
        target: WebPlaybackTarget,
        includeLines: Bool
    ) -> [String] {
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
        if includeLines {
            for line in target.lines {
                if let host = line.url.host {
                    hosts.insert(host.lowercased())
                }
            }
        }
        return Array(hosts).sorted()
    }

    private static func makePayload(
        target: WebPlaybackTarget,
        hints: WebNativeHints
    ) -> [String: Any] {
        // 206 逐条赋值防字典字面量 type-check 超时
        var payload: [String: Any] = [:]
        payload["allowedHosts"] = allowedHosts(
            target: target, includeLines: true)
        payload["hideSelectors"] = hints.hideSelectors
        payload["playSelectors"] = hints.playSelectors
        payload["qualitySelectors"] =
            hints.qualitySelectors
        payload["qualityItemSelectors"] =
            hints.qualityItemSelectors
        payload["qualityLabels"] = hints.qualityLabels
        payload["fullscreenSelectors"] =
            hints.fullscreenSelectors
        payload["playerSelectors"] = hints.playerSelectors
        payload["videoSelectors"] = hints.videoSelectors
        payload["closeSelectors"] = hints.closeSelectors
        payload["fillCss"] = hints.fillCss
        payload["autoPlay"] = hints.autoPlay
        // 210 优酷彻底关系统全屏，222 腾讯同层：
        // 只网页播+宿主底栏，hints 自动全屏对
        // inline 平台集合恒关（effectiveHints 已
        // 关过，这里再卡一道）
        let fullscreen: Bool = hints.fullscreen
            && !target.usesInlineHostControls
        payload["fullscreen"] = fullscreen
        payload["hideChrome"] = hints.hideChrome
        payload["lockScroll"] = hints.lockScroll
        payload["needsRelogin"] = target.needsRelogin
        let route: String = hints.route.isEmpty
            ? target.route : hints.route
        payload["route"] = route
        let borderless: Bool =
            hints.borderless || target.borderless
        payload["borderless"] = borderless
        let fsDelayTicks: Int =
            target.captureEnabled ? 25 : 0
        payload["fsDelayTicks"] = fsDelayTicks
        payload["fallbackHost"] =
            target.fallbackURL?.host ?? ""
        payload["fallbackPath"] =
            target.fallbackURL?.path ?? ""
        payload["platform"] = target.accountId
        payload["expectedDuration"] =
            target.expectedDuration
        payload["targetHost"] =
            target.url.host?.lowercased() ?? ""
        payload["targetPath"] = target.url.path
        payload["lines"] = linesPayload(
            target: target, borderless: borderless)
        return payload
    }

    private static func linesPayload(
        target: WebPlaybackTarget,
        borderless: Bool
    ) -> [[String: Any]] {
        var lines: [[String: Any]] = []
        for line in target.lines {
            var item: [String: Any] = [:]
            item["host"] =
                line.url.host?.lowercased() ?? ""
            item["path"] =
                line.url.path(percentEncoded: true)
            item["query"] =
                line.url.query(percentEncoded: true) ?? ""
            item["route"] = line.route
            item["playable"] = line.playable
            let lineBorderless: Bool
            if line.route == "embed" {
                lineBorderless = true
            } else if line.route.isEmpty {
                lineBorderless = borderless
            } else {
                lineBorderless = false
            }
            item["borderless"] = lineBorderless
            lines.append(item)
        }
        return lines
    }

    private static func jsonString(
        _ payload: [String: Any]
    ) -> String? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload),
            var json = String(data: data, encoding: .utf8)
        else { return nil }
        json = json.replacingOccurrences(
            of: "</", with: "<\\/")
        json = json.replacingOccurrences(
            of: "\u{2028}", with: "\\u2028")
        json = json.replacingOccurrences(
            of: "\u{2029}", with: "\\u2029")
        return json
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
        let script: String = hints.injectScript
            .trimmingCharacters(
                in: .whitespacesAndNewlines)
        let platforms: [String] = [
            "tencent", "iqiyi", "youku"]
        let platformOK: Bool =
            platforms.contains(target.accountId)
        let hintsPlatformOK: Bool =
            hints.platform.isEmpty
            || hints.platform == target.accountId
        guard !script.isEmpty, script.count <= 32768,
              !target.needsRelogin,
              platformOK, hintsPlatformOK
        else { return nil }
        let hosts: [String] = allowedHosts(
            target: target, includeLines: false)
        guard !hosts.isEmpty,
              let data = try? JSONSerialization.data(
                  withJSONObject: hosts),
              let hostsJSON = String(
                  data: data, encoding: .utf8)
        else { return nil }
        // 207 占位符替换零插值：原多行字符串内
        // 三元+拼接链插值正是 206:1131 超时点；
        // script 最后替换，脚本内含占位符字面
        // 也不会被二次替换
        var result: String = Self.injectTemplate
        result = result.replacingOccurrences(
            of: "__HOSTS_JSON__", with: hostsJSON)
        result = result.replacingOccurrences(
            of: "__NEUTRALIZER__",
            with: neutralizer(accountId: target.accountId))
        result = result.replacingOccurrences(
            of: "__INJECT_SCRIPT__", with: script)
        return result
    }

    /// inline 平台页中和全屏抢占（204 优酷，
    /// 222 腾讯）：源 injectScript 执行前再封
    /// 一次 requestFullscreen/webkitEnterFullscreen，
    /// 封堵脚本虽已最先装，源脚本不许把它顶回去
    private static func neutralizer(
        accountId: String
    ) -> String {
        guard WebPlaybackTarget
            .inlineHostControlPlatforms
            .contains(accountId) else { return "" }
        let guardJS: String = "try{Element.prototype.requestFullscreen=function(){return Promise.resolve();};if(window.HTMLVideoElement)HTMLVideoElement.prototype.webkitEnterFullscreen=function(){try{window.webkit.messageHandlers.lvguoNativeHints.postMessage({event:'fullscreen-blocked',detail:''});}catch(e){}};}catch(e){}"
        return guardJS
    }

    private static let injectTemplate: String = """
    (function(){try{
    if(window.__lvguoHintsInject)return;
    if(window.top!==window)return;
    var host=(location.hostname||'').toLowerCase();
    var allowed=__HOSTS_JSON__.some(function(d){
      return host===d||host.endsWith('.'+d);});
    if(!allowed)return;
    window.__lvguoHintsInject=1;
    try{
    __NEUTRALIZER__
    __INJECT_SCRIPT__
    }catch(e){}
    }catch(e){}})();
    """
}
