import Foundation

/// nativeHints 注入脚本（爱优腾 1.0.3）：整包
/// hints 经 JSON 编码传参（选择器不拼进 JS 字符串，
/// 防模块输入跳出脚本）；CSS 每条选择器独立成规则，
/// 一条失效不拖垮整表；JS 逐个 try 容错，选不到
/// 不报错。只在目标站/cookie 域名内生效，跳去
/// 其他域名不注入。用户主动暂停后不再抢播
enum WebNativeHintsScript {
    static let hintsTemplate: String = #"""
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
        // 206 逐条赋值防字典字面量 type-check 超时
        var payload: [String: Any] = [:]
        payload["allowedHosts"] = Array(hosts).sorted()
        payload["hideSelectors"] = hints.hideSelectors
        payload["playSelectors"] = hints.playSelectors
        payload["qualitySelectors"] = hints.qualitySelectors
        payload["qualityItemSelectors"] = hints.qualityItemSelectors
        payload["qualityLabels"] = hints.qualityLabels
        payload["fullscreenSelectors"] = hints.fullscreenSelectors
        payload["playerSelectors"] = hints.playerSelectors
        payload["videoSelectors"] = hints.videoSelectors
        payload["closeSelectors"] = hints.closeSelectors
        payload["fillCss"] = hints.fillCss
        payload["autoPlay"] = hints.autoPlay
        payload["fullscreen"] = hints.fullscreen
        payload["hideChrome"] = hints.hideChrome
        payload["lockScroll"] = hints.lockScroll
        payload["needsRelogin"] = target.needsRelogin
        let route: String = hints.route.isEmpty ? target.route : hints.route
        payload["route"] = route
        let borderless: Bool = hints.borderless || target.borderless
        payload["borderless"] = borderless
        payload["fsDelayTicks"] = target.captureEnabled ? 25 : 0
        payload["fallbackHost"] = target.fallbackURL?.host ?? ""
        payload["fallbackPath"] = target.fallbackURL?.path ?? ""
        payload["platform"] = target.accountId
        payload["expectedDuration"] = target.expectedDuration
        payload["targetHost"] = target.url.host?.lowercased() ?? ""
        payload["targetPath"] = target.url.path
        var lines: [[String: Any]] = []
        for line in target.lines {
            var item: [String: Any] = [:]
            item["host"] = line.url.host?.lowercased() ?? ""
            item["path"] = line.url.path(percentEncoded: true)
            item["query"] = line.url.query(percentEncoded: true) ?? ""
            item["route"] = line.route
            item["playable"] = line.playable
            let lineBorderless: Bool
            if line.route == "embed" { lineBorderless = true }
            else if line.route.isEmpty { lineBorderless = borderless }
            else { lineBorderless = false }
            item["borderless"] = lineBorderless
            lines.append(item)
        }
        payload["lines"] = lines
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
        return Self.hintsTemplate.replacingOccurrences(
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
