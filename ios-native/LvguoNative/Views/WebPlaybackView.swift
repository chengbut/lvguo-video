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
    static func store(for moduleId: String) -> WKWebsiteDataStore {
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
        return WKWebsiteDataStore(forIdentifier: uuid)
    }

    /// 退出登录整库清空（cookie/缓存/本地存储全清）
    static func clear(moduleId: String) {
        let store = store(for: moduleId)
        store.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) {}
    }
}

/// 内嵌网页播放呈现目标（三平台 webPlayback）：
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
    /// （三平台 1.0.2）：需重登时页内提示，关页把
    /// 页内新登录会话 pullSession 回传源，状态才
    /// 能从失效变已登录，不反复提示
    var accountId: String = ""
    var cookieDomains: [String] = []
    var needsRelogin: Bool = false
    var userAgent: String = ""
    /// 原生化提示（三平台 1.0.3 nativeHints）：
    /// 有则注入藏边框/最高清/全屏脚本，无则旧行为
    var nativeHints: WebNativeHints? = nil
}


/// nativeHints 注入脚本（三平台 1.0.3）：整包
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
        for domain in target.cookieDomains
            + hints.sessionWarmCookieDomains {
            hosts.insert(domain.lowercased())
        }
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
            // 登录失效时不藏边框/不全屏/不锁滚动，
            // 登录入口与付费墙不能被压在播放器下；
            // 只保留自动播放尝试
            "autoPlay": hints.autoPlay,
            "fullscreen": hints.fullscreen
                && !target.needsRelogin,
            "hideChrome": hints.hideChrome
                && !target.needsRelogin,
            "lockScroll": hints.lockScroll
                && !target.needsRelogin,
            "needsRelogin": target.needsRelogin,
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
        function clickEl(el){try{el.click();return true;}
          catch(e){return false;}}
        function applyCSS(){
          if(!H.hideChrome&&!H.lockScroll
             &&!H.fullscreen)return;
          // inline style 逐元素设，不拼样式表文本
          // （防选择器 CSS 注入）；藏之前跳过视频
          // 本体/含视频的容器，防误藏成黑屏
          try{
            document.documentElement.style
              .setProperty('background','#000','important');
            if(document.body){
              var bs=document.body.style;
              bs.setProperty('background','#000','important');
              bs.setProperty('margin','0','important');
              bs.setProperty('padding','0','important');
              if(H.lockScroll)bs.setProperty(
                'overflow','hidden','important');}
          }catch(e){}
          if(H.hideChrome)
          q(H.hideSelectors).forEach(function(el){
            try{
              if(el.tagName==='VIDEO'
                 ||el.tagName==='HTML'
                 ||el.tagName==='BODY')return;
              if(el.querySelector
                 &&el.querySelector('video'))return;
              el.style.setProperty(
                'display','none','important');
            }catch(e){}});
          if(H.hideChrome||H.fullscreen)
          q(H.playerSelectors).forEach(function(el){
            try{
              var st=el.style;
              st.setProperty('position','fixed','important');
              st.setProperty('inset','0','important');
              st.setProperty('width','100%','important');
              st.setProperty('height','100%','important');
              st.setProperty('max-width','none','important');
              st.setProperty('max-height','none','important');
              st.setProperty('z-index','2147483000','important');
              st.setProperty('background','#000','important');
            }catch(e){}});
          q(H.videoSelectors).forEach(function(el){
            try{
              if(el.tagName!=='VIDEO')return;
              el.style.setProperty(
                'width','100%','important');
              el.style.setProperty(
                'height','100%','important');
              el.style.setProperty(
                'object-fit','contain','important');
              el.style.setProperty(
                'background','#000','important');
            }catch(e){}});
        }
        var wasPlaying=false,userPaused=false;
        var qualityClickAt=0;
        document.addEventListener('playing',function(){
          wasPlaying=true;userPaused=false;},true);
        document.addEventListener('pause',function(e){
          var v=e.target;
          // 切清晰度后 2 秒内的 pause 是换档不是
          // 用户暂停，不闩死补播/全屏
          if(Date.now()-qualityClickAt<2000)return;
          if(wasPlaying&&v&&v.currentTime>0
             &&!v.ended&&!v.seeking)userPaused=true;
        },true);
        function videoEl(){
          var vs=q(H.videoSelectors);
          for(var i=0;i<vs.length;i++){
            if(vs[i].tagName==='VIDEO')return vs[i];}
          return document.querySelector('video');
        }
        function closePopups(){
          if(H.needsRelogin||tick>30)return;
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
        function tryPlay(){
          if(!H.autoPlay||userPaused)return;
          var v=videoEl();if(!v)return;
          if(!v.paused&&!v.ended)return;
          try{var pr=v.play();
            if(pr&&pr.catch)pr.catch(function(){});
          }catch(e){}
          if(v.paused&&playClicks<6
             &&Date.now()-lastPlayClickAt>2000){
            var btns=q(H.playSelectors).filter(visible);
            if(btns.length&&clickEl(btns[0])){
              playClicks++;
              lastPlayClickAt=Date.now();}
          }
        }
        var qualityDone=false,qualityRounds=0;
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
                qualityDone=true;
                qualityClickAt=Date.now();
                report('quality',labels[i]);
                return true;}
            }
          }
          return false;
        }
        function tryQuality(){
          if(qualityDone||qualityRounds>=3)return;
          if(!(H.qualityLabels||[]).length){
            qualityDone=true;return;}
          qualityRounds++;
          var items=q(H.qualityItemSelectors)
            .filter(visible);
          if(items.length&&pickQuality(items))return;
          var btn=q(H.qualitySelectors)
            .filter(visible)[0];
          if(!btn)return;
          if(!clickEl(btn))return;
          setTimeout(function(){
            var opened=q(H.qualityItemSelectors)
              .filter(visible);
            if(!pickQuality(opened)){
              clickEl(btn);}
          },700);
        }
        var fsDone=false;
        function tryFullscreen(){
          if(!H.fullscreen||fsDone||userPaused)return;
          if(!qualityDone&&qualityRounds<3)return;
          var v=videoEl();
          if(!v||v.paused||v.ended)return;
          fsDone=true;
          try{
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
        try{
          observer=new MutationObserver(function(){
            if(obsTimer)return;
            obsTimer=setTimeout(function(){
              obsTimer=null;applyCSS();},300);
          });
          observer.observe(document.documentElement,
            {childList:true,subtree:true});
        }catch(e){}
        var tick=0;
        var timer=setInterval(function(){
          tick++;applyCSS();closePopups();tryPlay();
          if(tick===4||tick===10||tick===20){
            tryQuality();}
          if(tick>=8)tryFullscreen();
          if(tick>=60){clearInterval(timer);
            if(observer)observer.disconnect();}
        },500);
        }catch(e){}})();
        """#
        return template.replacingOccurrences(
            of: "__HINTS_JSON__", with: json)
    }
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

    private var autoHideChrome: Bool {
        target.nativeHints != nil && !target.needsRelogin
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
        VStack(spacing: 0) {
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
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
                VStack(alignment: .leading, spacing: 1) {
                    Text(target.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if target.needsRelogin {
                        Text("登录已失效，可在页内重新登录")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    } else if !target.platform.isEmpty {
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
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(
                            Color.white.opacity(0.12),
                            in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新")
                if let app = target.appURL {
                    Button("官方App") {
                        Task { @MainActor in
                            _ = await UIApplication.shared.open(app)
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
            .padding(.top, 14)
            .padding(.bottom, 12)
          }
            ZStack {
                WebPlaybackWebView(
                    target: target,
                    reloadToken: reloadToken,
                    onLoading: { loading = $0 },
                    onError: { errorText = $0 })
                if loading, errorText == nil {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                }
                if let errorText {
                    VStack(spacing: 12) {
                        Text("播放页加载失败")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                        Button("重试") {
                            self.errorText = nil
                            loading = true
                            reloadToken += 1
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 9)
                        .background(Color.accentColor, in: Capsule())
                        .buttonStyle(.plain)
                    }
                    .padding(24)
                }
            }
        }
        .background(Color.black)
        .overlay(alignment: .top) {
            if !showChrome {
                Color.clear
                    .frame(height: 44)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(
                            .easeInOut(duration: 0.25)) {
                            showChrome = true
                        }
                        scheduleChromeHide()
                    }
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            scheduleChromeHide()
            if autoHideChrome,
               target.nativeHints?.fullscreen == true {
                requestOrientation(.landscape)
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if autoHideChrome,
               target.nativeHints?.fullscreen == true {
                requestOrientation(.portrait)
            }
        }
    }
}

private struct WebPlaybackWebView: UIViewRepresentable {
    let target: WebPlaybackTarget
    let reloadToken: Int
    let onLoading: (Bool) -> Void
    let onError: (String?) -> Void

    /// 生效 hints：平台与账号槽位对不上时整段不认
    /// （防串平台选择器），对得上/未声明平台才注入
    var effectiveHints: WebNativeHints? {
        guard let hints = target.nativeHints else {
            return nil
        }
        if !hints.platform.isEmpty,
           !target.accountId.isEmpty,
           hints.platform != target.accountId {
            return nil
        }
        return hints
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onLoading: onLoading, onError: onError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // 与登录页同一个模块持久化库：已登录状态
        // 直接带进播放页
        configuration.websiteDataStore =
            ModuleWebDataStore.store(for: target.moduleId)
        configuration.allowsInlineMediaPlayback = true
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
            // preloadUrls 只 TLS 预热不打接口；
            // sessionWarm 靠与登录共用的持久化
            // cookie 库天然满足（只注入不探活，
            // 宿主不后台校验登录态）
            WebPreconnect.warm(urls: hints.preloadUrls)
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
                       : ""))
        }
        let webView = WKWebView(
            frame: .zero, configuration: configuration)
        // UA 与登录/模块取流一致，会话指纹不分叉
        webView.customUserAgent = target.userAgent.isEmpty
            ? ModuleHostBridge.defaultUserAgent
            : target.userAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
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
        webView.load(URLRequest(url: target.url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onLoading = onLoading
        context.coordinator.onError = onError
        if context.coordinator.loadedToken != reloadToken {
            context.coordinator.loadedToken = reloadToken
            // 刷新后自动播放兜底要能重新注入
            context.coordinator.autoplayInjected = false
            uiView.load(URLRequest(url: target.url))
        }
    }

    static func dismantleUIView(
        _ uiView: WKWebView, coordinator: Coordinator
    ) {
        uiView.configuration.userContentController
            .removeScriptMessageHandler(
                forName: "lvguoNativeHints")
        uiView.stopLoading()
        // 关页即停声：页面视频不许在后台继续播
        uiView.evaluateJavaScript(
            "document.querySelectorAll('video')"
                + ".forEach(function(v){v.pause();});",
            completionHandler: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate,
        WKUIDelegate, WKScriptMessageHandler {
        var onLoading: (Bool) -> Void
        var onError: (String?) -> Void
        weak var webView: WKWebView?
        var loadedToken = 0
        var autoplayInjected = false
        var hasNativeHints = false
        private var blockedSchemeLogged = false
        private var hintEventsLogged = Set<String>()

        /// nativeHints 脚本回报：只记事件名+短详情，
        /// 同事件去重不刷屏；页面可伪造，故详情截断
        /// 且不据此做任何动作
        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == "lvguoNativeHints",
                  let body = message.body as? [String: Any]
            else { return }
            let event = String(
                (body["event"] as? String ?? "")
                    .prefix(24))
            let detail = String(
                (body["detail"] as? String ?? "")
                    .prefix(40))
            guard event == "quality"
                    || event == "fullscreen"
            else { return }
            let key = event + "|" + detail
            guard hintEventsLogged.count < 2,
                  hintEventsLogged.insert(key).inserted
            else { return }
            DiaryStore.shared.add(
                "内嵌网页原生化回报：\(event)"
                    + (detail.isEmpty ? "" : " \(detail)"))
        }

        init(onLoading: @escaping (Bool) -> Void,
             onError: @escaping (String?) -> Void) {
            self.onLoading = onLoading
            self.onError = onError
        }

        /// 页面内导航只放行 http/https：官方页常自
        /// 动尝试拉起官方 App（自定义 scheme），一
        /// 律拦下留在内嵌页，无感播放不被踢出去；
        /// 用户想去官方 App 点顶部按钮
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let scheme = navigationAction.request.url?
                .scheme?.lowercased() ?? ""
            if scheme == "http" || scheme == "https"
                || scheme == "about" || scheme == "data"
                || scheme == "blob" {
                decisionHandler(.allow)
                return
            }
            if !blockedSchemeLogged {
                blockedSchemeLogged = true
                DiaryStore.shared.add(
                    "内嵌网页播放：拦下页面拉起外部 App"
                        + "（scheme=\(scheme)），留在页内播放")
            }
            decisionHandler(.cancel)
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
               scheme == "http" || scheme == "https" {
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

        func webView(
            _ webView: WKWebView,
            didFinish navigation: WKNavigation!
        ) {
            onLoading(false)
            onError(nil)
            DiaryStore.shared.add(
                "内嵌网页播放页加载完成："
                    + "\(webView.url?.host ?? "?")"
                    + "\(webView.url?.path ?? "")")
            // 自动播放兜底只注入一次：SPA 多次
            // didFinish 叠 interval 会把用户暂停又
            // 抢播起来
            // 有 nativeHints 时播放由 hints 脚本管
            // （含用户暂停守卫），旧兜底不再叠加抢播
            guard !hasNativeHints,
                  !autoplayInjected else { return }
            autoplayInjected = true
            // 自动播放兜底：官方页播放器就绪后对
            // video 元素补一次 play（已在播则无害），
            // 短间隔重试几次等播放器挂载，不点页面
            // 控件、不改页面结构
            let script = """
            (function(){var n=0;var t=setInterval(function(){\
            var vs=document.querySelectorAll('video');\
            var playing=false;\
            vs.forEach(function(v){if(!v.paused&&!v.ended)\
            {playing=true;}});\
            if(playing||++n>20){clearInterval(t);return;}\
            vs.forEach(function(v){try{var p=v.play();\
            if(p&&p.catch){p.catch(function(){});}}\
            catch(e){}});},500);})();
            """
            webView.evaluateJavaScript(
                script, completionHandler: nil)
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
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
            onLoading(false)
            onError(error.localizedDescription)
            DiaryStore.shared.add(
                "内嵌网页播放页加载失败（初始）："
                    + error.localizedDescription)
        }
    }
}
