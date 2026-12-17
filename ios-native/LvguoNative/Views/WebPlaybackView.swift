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
        let borderlessRoute =
            provider.manifest.hasBorderlessPlayback
            ? ext.route : ""
        let borderless =
            provider.manifest.hasBorderlessPlayback
            && ext.borderless
        var gatedHints: WebNativeHints?
        if provider.manifest.hasWebNativeHints,
           var hints = ext.nativeHints {
            if borderless || hints.borderless {
                hints.hideSelectors = []
                hints.hideChrome = false
                hints.closeSelectors = []
            }
            hints.preloadUrls = hints.preloadUrls.filter {
                URL(string: $0)?.host.map {
                    provider.manifest.allowsHost($0)
                } ?? false
            }
            gatedHints = hints
        }
        return WebPlaybackTarget(
            url: web, title: title,
            platform: ext.platform,
            moduleId: provider.manifest.id,
            appURL: ext.appURL,
            accountId: ext.accountId,
            cookieDomains: ext.cookieDomains,
            needsRelogin: ext.needsRelogin,
            userAgent: ext.userAgent,
            nativeHints: gatedHints,
            fallbackURL: provider.manifest
                .hasBorderlessPlayback
                ? ext.fallbackURL : nil,
            route: borderlessRoute,
            borderless: borderless)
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
        if borderless || hints.borderless {
            hints.hideSelectors = []
            hints.hideChrome = false
            hints.closeSelectors = []
            hints.borderless = true
            if hints.route.isEmpty { hints.route = route }
        }
        return hints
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
        // allowedHosts 只认 target/fallback 主机
        // 及子域（JS 侧 endsWith 子域判定）：cookie
        // 域名/sessionWarm 域名不再放行 hints 注
        // 入，防选择器脚本跑到同平台其他子站；
        // 导航放行不动，官方页子域资源不受影响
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
            // 时不注入，播放器 fixed 铺满会盖住
            // 登录入口/付费墙；embed 无边框照常
            // 注入（正是防缩角落的主场景）
            "fillCss": hints.fillCss,
            // 登录失效时不藏边框/不全屏/不锁滚动，
            // 登录入口与付费墙不能被压在播放器下；
            // 只保留自动播放尝试
            "autoPlay": hints.autoPlay,
            // 登录失效也铺满/藏边框/全屏：失效只
            // 影响画质档位，不能让画面缩成小条；
            // 失效提示改宿主小胶囊，不占屏
            "fullscreen": true,
            "hideChrome": true,
            "lockScroll": true,
            "needsRelogin": target.needsRelogin,
            "route": hints.route.isEmpty
                ? target.route : hints.route,
            "borderless": hints.borderless
                || target.borderless,
            "fallbackHost": target.fallbackURL?.host ?? "",
            "fallbackPath": target.fallbackURL?.path ?? "",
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
        var B=!!H.borderless&&!(H.fallbackHost
          &&host===H.fallbackHost
          &&location.pathname===H.fallbackPath);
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
              +'#player{width:100%!important;'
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
                  fr.style.setProperty(
                    'width','100%','important');
                  fr.style.setProperty(
                    'height','100%','important');
                  fr.style.setProperty(
                    'border','0','important');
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
                    n.className=n.className.replace(
                      /\S*(mini|small|float|pip|corner)\S*/gi,
                      '');
                  }
                }catch(e){}
                n.style.setProperty(
                  'max-width','none','important');
                n.style.setProperty(
                  'max-height','none','important');
                n.style.setProperty(
                  'transform','none','important');
                n=n.parentElement;
              }
              if(Date.now()-lastResizeAt>1500){
                lastResizeAt=Date.now();
                window.dispatchEvent(
                  new Event('resize'));
              }
            }
          }catch(e){}
        }
        function applyCSS(){
          applyFillCss();
          fillGeneric();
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
              if(!B){
                bs.setProperty('margin','0','important');
                bs.setProperty('padding','0','important');}
              if(H.lockScroll)bs.setProperty(
                'overflow','hidden','important');}
          }catch(e){}
          if(H.hideChrome&&!B)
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
          // 同安卓 390 真机结论：embed 也要铺满
          // ——txp 内层容器按原始尺寸钉死缩在
          // 角落，只靠 fillCss（旧源无）不够；
          // 播放器 fixed 铺满+video 100% 通用兜底
          if(H.hideChrome||H.fullscreen||B)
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
        var qualityClickAt=0,playingReported=false;
        document.addEventListener('playing',function(){
          wasPlaying=true;userPaused=false;
          if(!playingReported){
            playingReported=true;
            report('playing','');
          }},true);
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
        function tryPlay(){
          if(!H.autoPlay||userPaused)return;
          var v=videoEl();if(!v)return;
          if(!v.paused&&!v.ended)return;
          try{var pr=v.play();
            if(pr&&pr.catch)pr.catch(function(){});
          }catch(e){}
          if(v.paused&&playClicks<8
             &&Date.now()-lastPlayClickAt>900){
            var btns=q(H.playSelectors).filter(visible);
            if(btns.length&&clickEl(btns[0])){
              playClicks++;
              lastPlayClickAt=Date.now();
              return;
            }
            // 同安卓 390：选择器全 miss 点播放器
            // 中央（大播放钮/封面层常只认中央点按）
            var box=q(H.playerSelectors)
              .filter(visible)[0]||v;
            var r=box.getBoundingClientRect();
            if(r.width>80&&r.height>60){
              var hit=document.elementFromPoint(
                r.left+r.width/2,r.top+r.height/2);
              if(hit&&clickEl(hit)){
                playClicks++;
                lastPlayClickAt=Date.now();
              }
            }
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
          if(qualityDone||qualityRounds>=12)return;
          if(!(H.qualityLabels||[]).length){
            qualityDone=true;return;}
          qualityRounds++;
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
          if(!clickEl(btn))return;
          setTimeout(function(){
            var opened=q(H.qualityItemSelectors)
              .filter(visible);
            if(!pickQuality(opened)){
              clickEl(btn);}
          },400);
        }
        var fsDone=false;
        function tryFullscreen(){
          if(!H.fullscreen||fsDone||userPaused)return;
          if(!qualityDone&&qualityRounds<2)return;
          var v=videoEl();
          if(!v||v.paused||v.ended)return;
          fsDone=true;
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
          // 同安卓 390 节奏：400ms 轮询，一播就
          // 选最高清（不等固定秒数），选完/试满
          // 2 轮即全屏，加载快不干等
          if(wasPlaying)tryQuality();
          else if(tick===6||tick===15)tryQuality();
          if(wasPlaying)tryFullscreen();
          if(tick>=75){clearInterval(timer);
            if(observer)observer.disconnect();}
        },400);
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
    @State private var toast: String?
    @State private var toastToken = 0

    init(target: WebPlaybackTarget) {
        self.target = target
        // 有 hints/无边框的网页播放进页即只剩画面：
        // 顶栏初始就藏（顶部小把手可唤出关闭/刷新），
        // 不摆加载提示、不等开播才撤栏（178）
        _showChrome = State(initialValue:
            target.effectiveHints == nil && !target.borderless)
    }

    private var autoHideChrome: Bool {
        target.effectiveHints != nil || target.borderless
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
                    onLoading: { loading = $0 },
                    onError: { errorText = $0 },
                    // 加载过程不摆提示（178）：拦深链、
                    // 切原页、加载慢都只记日记，画面
                    // 自己说话，不弹胶囊打扰
                    onBlockedScheme: {},
                    onFallback: {},
                    onPlaying: {
                        // 真开始播才撤转圈+藏顶栏
                        // （同安卓 390），只剩画面
                        loading = false
                        if autoHideChrome {
                            withAnimation(
                                .easeInOut(duration: 0.25)
                            ) { showChrome = false }
                        }
                    },
                    onStalled: {})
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
                }
                scheduleChromeHide()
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
    let onLoading: (Bool) -> Void
    let onError: (String?) -> Void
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
        coordinator.fallbackURL = target.fallbackURL
        coordinator.route = target.route
        coordinator.needsRelogin = target.needsRelogin
        return coordinator
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // 与登录页同一个模块持久化库：已登录状态
        // 直接带进播放页
        configuration.websiteDataStore =
            ModuleWebDataStore.store(for: target.moduleId)
        // 系统原生播放器体验：有 hints 的爱优腾
        // 网页播放不走页内小窗，一播即进 iOS
        // 原生全屏播放器（原生控件/手势/进度/
        // 画中画），不再是网页控件散在黑边里；
        // 无 hints 旧源维持页内播放
        configuration.allowsInlineMediaPlayback =
            effectiveHints == nil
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
        let webView = WKWebView(
            frame: .zero, configuration: configuration)
        // UA 与登录/模块取流一致，会话指纹不分叉
        webView.customUserAgent = target.userAgent.isEmpty
            ? ModuleHostBridge.defaultUserAgent
            : target.userAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        if hints != nil {
            webView.scrollView.isScrollEnabled = false
            webView.scrollView.bounces = false
        }
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        context.coordinator.webView = webView
        context.coordinator.loadedToken = reloadToken
        context.coordinator.noteLoadStarted()
        webView.load(URLRequest(url: target.url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onLoading = onLoading
        context.coordinator.onError = onError
        context.coordinator.onBlockedScheme = onBlockedScheme
        context.coordinator.onFallback = onFallback
        context.coordinator.onPlaying = onPlaying
        context.coordinator.onStalled = onStalled
        if context.coordinator.loadedToken != reloadToken {
            context.coordinator.loadedToken = reloadToken
            // 刷新后自动播放兜底要能重新注入，
            // 旧空白看守作废（防刷新中误判回退）
            context.coordinator.noteManualReload()
            // 刷新当前页（页内已选集/跳转不回原始
            // URL）；还没加载出 URL 才载目标地址
            if uiView.url != nil {
                uiView.reload()
            } else {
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
        var onBlockedScheme: () -> Void = {}
        var onFallback: () -> Void = {}
        var onPlaying: () -> Void = {}
        var onStalled: () -> Void = {}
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
        /// 主路线已首次加载完成：之后的页内导航
        /// （登录/选集/付费墙）失败不再 yank 回
        /// 原页，只有空白看守还能触发回退
        private var mainRouteFinished = false
        private var watchdogToken = 0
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
            if event == "playing" {
                if !playingSeen {
                    playingSeen = true
                    DiaryStore.shared.add(
                        "内嵌网页播放已开始："
                            + "\(route.isEmpty ? "主" : route)路线"
                            + " 耗时\(Int(Date().timeIntervalSince(loadStartedAt) * 1000))ms")
                    onPlaying()
                }
                return
            }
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

        func noteManualReload() {
            autoplayInjected = false
            watchdogToken += 1
            noteLoadStarted()
        }

        /// 卡死快速兜底（同安卓 390，真机腾讯卡
        /// 黑屏长等）：主路线 9 秒未真开始播直接
        /// 切原页，不等无-video 看守的 15 秒；
        /// 无回退/已回退 16 秒未播轻提示可刷新。
        /// 需重登不切页（用户可能正在页内登录）
        func noteLoadStarted() {
            playingSeen = false
            loadStartedAt = Date()
            stallToken += 1
            // 无 hints 没注入 playing 回报脚本，
            // playingSeen 永假，看守会误切/误报；
            // 旧源维持 didFinish 撤转圈旧行为
            guard hasNativeHints else { return }
            let token = stallToken
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 9
            ) { [weak self] in
                guard let self,
                      token == self.stallToken,
                      !self.playingSeen,
                      !self.needsRelogin,
                      let webView = self.webView
                else { return }
                if self.tryFallback(
                    webView, reason: "9秒未开始播放",
                    fromWatchdog: true) {
                    return
                }
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 7
                ) { [weak self] in
                    guard let self,
                          token == self.stallToken,
                          !self.playingSeen
                    else { return }
                    DiaryStore.shared.add(
                        "内嵌网页播放16秒未开始播放，"
                            + "提示可刷新")
                    self.onLoading(false)
                    self.onStalled()
                }
            }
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
                // 只轻提示一次，不反复打扰播放
                onBlockedScheme()
            }
            decisionHandler(.cancel)
        }

        /// 主路线失败回退原官方播放页：导航失败、
        /// 主框架 HTTP>=400、或 embed/lite 加载完
        /// 15 秒仍无 video 元素（被拦/空白播放器）
        /// 时触发；只一次，回退页失败不再跳
        @discardableResult
        private func tryFallback(
            _ webView: WKWebView, reason: String,
            fromWatchdog: Bool = false
        ) -> Bool {
            guard let fallback = fallbackURL,
                  !fallbackTried,
                  fromWatchdog || !mainRouteFinished,
                  webView.url != fallback
            else { return false }
            fallbackTried = true
            watchdogToken += 1
            autoplayInjected = false
            noteLoadStarted()
            DiaryStore.shared.add(
                "内嵌网页播放：\(route.isEmpty ? "主" : route)"
                    + "路线\(reason)，回退原官方播放页 "
                    + "\(fallback.host ?? "?")"
                    + "\(fallback.path)")
            onError(nil)
            onLoading(true)
            onFallback()
            webView.load(URLRequest(url: fallback))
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
            if navigationResponse.isForMainFrame,
               let http = navigationResponse.response
                   as? HTTPURLResponse,
               http.statusCode >= 400,
               fallbackURL != nil, !fallbackTried,
               http.url != fallbackURL,
               webView.url != fallbackURL {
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
            // embed/lite 空白被拦看守：加载完 15 秒
            // 仍无 video 元素判主路线被拦，回退原页。
            // 需重登时不看守（用户可能正在页内登录，
            // 不能中途切页）；慢网 video 元素通常先于
            // 出画挂载，误判概率低，日记留痕可查
            if fallbackURL != nil, !fallbackTried,
               !mainRouteFinished, !needsRelogin,
               route == "embed" || route == "lite" {
                watchdogToken += 1
                let token = watchdogToken
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 15) { [weak self, weak webView] in
                    guard let self, let webView,
                          token == self.watchdogToken,
                          !self.fallbackTried
                    else { return }
                    // video 在嵌套 iframe 里也算有
                    // 播放器；密码框在场是登录页，
                    // 用户可能正在输入，绝不切走
                    webView.evaluateJavaScript(
                        "!!document.querySelector("
                            + "'video,iframe,"
                            + "input[type=\"password\"]')"
                    ) { result, _ in
                        guard token == self.watchdogToken,
                              (result as? Bool) == false
                        else { return }
                        self.tryFallback(
                            webView,
                            reason: "加载后无视频元素",
                            fromWatchdog: true)
                    }
                }
            }
            if !fallbackTried {
                mainRouteFinished = true
            }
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
