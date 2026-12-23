import Foundation

/// hints JS 模板分片（207）：984 行巨型 raw
/// string 单表达式令 type-check 超时，拆
/// 四片独立 static let 再 joined 拼回，
/// 内容逐字不变（分片边界以换行连接）
extension WebNativeHintsScript {
    static let hintsPart1: String = #"""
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
    // 229 腾讯桌面原页判据一处：撤遮挡/点按
    // 纪律/藏边框先行/减负都只认这条线，
    // lite/embed 与另两家形态分毫不动
    function txPage(){
      return H.platform==='tencent'
        &&ROUTE==='page'&&!B;}
    window.__lvguoSetLine=function(route,bl){
      if(route)ROUTE=route;
      B=!!bl;
      try{installHideCss();}catch(e){}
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
    var obsRetired=false;
    function startObserver(){
      if(observer||window.__lvguoBare)return;
      // 229 起播满 20 秒退役的 observer 不被
      // setLine 重新武装（腾讯 page；晚挂载
      // 靠源静态表+藏边框表兜，不再常驻重排）
      if(obsRetired&&txPage())return;
      try{
        observer=new MutationObserver(function(){
          if(obsTimer)return;
          // 229 腾讯 page 未起播节流 300→1500：
          // txp 初始化 DOM 高频变动，每 300ms
          // 全量 applyCSS 是给 WebContent 常驻
          // 加压；tryPlay 仍 400ms 不拖起播
          var delay=(txPage()&&!wasPlaying)
            ?1500:300;
          obsTimer=setTimeout(function(){
            obsTimer=null;applyCSS();},delay);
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
    var setImpCache=new WeakMap();
    function setImp(el,prop,val){
      try{
        if(!el||!el.style)return;
        // 229 同值短路：要写的值和上次写的一样、
        // 且 inline 现值仍是我们写进去的归一值
        // （#000 会被归一成 rgb()，比字面量没用，
        // 所以缓存存归一结果），就别再写一遍逼
        // 样式重算。官方改过 inline 时现值对不
        // 上缓存，照常补写，语义不变
        var cache=setImpCache.get(el);
        if(cache&&cache[prop]
           &&cache[prop][0]===val
           &&el.style.getPropertyValue(prop)
             ===cache[prop][1]
           &&el.style.getPropertyPriority(prop)
             ==='important')return;
        // 简写先记长写原值（199 核验 P2）：
        // 裸开 removeProperty(简写) 会连带
        // 删官方 inline 长写，逆序还原时
        // 长写在简写之后恢复不被吞
        (longhands[prop]||[]).forEach(
          function(lp){recordImp(el,lp);});
        recordImp(el,prop);
        el.style.setProperty(prop,val,'important');
        if(!cache){cache={};
          setImpCache.set(el,cache);}
        cache[prop]=[val,
          el.style.getPropertyValue(prop)];
      }catch(e){}}
    function touchClass(el){
      try{
        for(var i=0;i<touchedClass.length;i++)
          if(touchedClass[i][0]===el)return;
        touchedClass.push([el,el.className]);
      }catch(e){}}
    window.__lvguoRestoreBare=function(){
      window.__lvguoBare=1;
      ['lvguo-fill-css','lvguo-generic-fill',
       'lvguo-hide-css']
      .forEach(function(id){
        var el=document.getElementById(id);
        if(el)el.remove();});
      window.__lvguoHideCss=0;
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
      // 229 截断按事件放宽：选清要报清点了什么
      // 结果如何（80 字装不下）、起播分段计时
      // 一行更长；宿主侧同口径再卡一道
      var limit=ev==='boottiming'?900:200;
      window.webkit.messageHandlers.lvguoNativeHints
        .postMessage({event:ev,
          detail:String(detail||'').slice(0,limit)});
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
    // 229 藏边框 CSS 先行（只腾讯 page）：
    // document-start 静态表逐条成规则，边框
    // 元素一挂载就被藏，不用等 applyCSS 轮询
    // 逐个改 inline（那正是起播期重排大头）。
    // :not(:has(video,iframe,canvas)) 是保护
    // 本体：播放器晚挂载进容器那一刻规则自己
    // 失效，静态表藏不掉播放器。一条选择器
    // 失效只丢自己那条；含花括号/分号之类能
    // 跳出规则的声明直接丢弃，不拼进样式表
    function installHideCss(){
      if(!txPage()||window.__lvguoHideCss
         ||window.__lvguoBare||H.needsRelogin)
        return;
      if(loginPage())return;
      var sels=H.hideSelectors||[];
      if(!sels.length)return;
      var rules=[];
      sels.forEach(function(sel){
        var s=String(sel||'').trim();
        if(!s||/[{};<>@\\]/.test(s)
           ||s.indexOf('\n')>=0)return;
        rules.push(':is('+s+')'
          +':not(:has(video,iframe,canvas))'
          +'{display:none!important}');});
      if(!rules.length)return;
      try{
        var el=document.createElement('style');
        el.id='lvguo-hide-css';
        el.textContent=rules.join('\n');
        (document.head
          ||document.documentElement)
          .appendChild(el);
        window.__lvguoHideCss=1;
      }catch(e){}
    }
    try{installHideCss();}catch(e){}
    // 229 页内 preconnect（腾讯 v.qq.com）：
    // 取流域和静态资源域在官方 JS 发请求前先
    // 暖连接。pbaccess 带和不带 crossOrigin
    // 各一条——带 CORS 的请求和不带的连接不
    // 通用，少一条就有一路还得现握手
    try{
      if(H.platform==='tencent'
         &&host==='v.qq.com'){
        [['https://pbaccess.video.qq.com',1],
         ['https://pbaccess.video.qq.com',0],
         ['https://ltsyz.gtimg.com',0]]
        .forEach(function(pair){
          var l=document.createElement('link');
          l.rel='preconnect';l.href=pair[0];
          if(pair[1])l.crossOrigin='anonymous';
          (document.head
            ||document.documentElement)
            .appendChild(l);});
      }
    }catch(e){}
    // 229 起播分段计时（只腾讯）：17.5 秒到底
    // 慢在页面、播放器挂载、取流还是首帧，
    // 以前只有总耗时。页内记 video 首次出现/
    // loadstart/元数据/canplay/playing、点按
    // 账本（几次/何时/当时有没有 video/钮类
    // 名）、资源主机首见时刻——只主机和毫秒，
    // 路径查询一概不记。起播后一行报宿主
    var bootMarks={},bootClicks=[],bootHosts={};
    var bootReported=false;
    function bootMark(name){
      if(H.platform!=='tencent')return;
      if(!(name in bootMarks))
        bootMarks[name]=Math.round(
          performance.now());}
    try{
      if(H.platform==='tencent'){
        ['loadstart','loadedmetadata','canplay']
        .forEach(function(ev){
          document.addEventListener(ev,
            function(){bootMark(ev);},true);});
        var bootPO=new PerformanceObserver(
          function(list){
            list.getEntries().forEach(function(e){
              try{
                var h=new URL(e.name).hostname;
                if(h&&!(h in bootHosts)
                   &&Object.keys(bootHosts).length<24)
                  bootHosts[h]=Math.round(
                    e.startTime);
              }catch(x){}});});
        bootPO.observe({type:'resource',
          buffered:true});
      }
    }catch(e){}
    function reportBootTiming(){
      if(bootReported
         ||H.platform!=='tencent')return;
      bootReported=true;
      try{
        var marks=['video','loadstart',
          'loadedmetadata','canplay','playing']
          .map(function(k){
            return k+'='+(k in bootMarks
              ?bootMarks[k]+'ms':'无');})
          .join(' ');
        var clicks=bootClicks.slice(0,10)
          .map(function(c){
            return c[0]+'ms/'
              +(c[1]?'有video':'无video')
              +'/'+c[2];}).join(',');
        var hosts=Object.keys(bootHosts)
          .sort(function(a,b){
            return bootHosts[a]-bootHosts[b];})
          .slice(0,14)
          .map(function(h){
            return h+'@'+bootHosts[h];})
          .join(',');
        report('boottiming',marks
          +' 点按'+bootClicks.length+'次['
          +clicks+'] 资源主机首见['+hosts+']');
      }catch(e){}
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
    """#

    static let hintsPart2: String = #"""
          (document.head
            ||document.documentElement)
            .appendChild(el);
        }
        if(el.textContent!==H.fillCss)
          el.textContent=H.fillCss;
      }catch(e){}
    }
    var lastResizeAt=0,lastResizeSig='';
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
            // 229 腾讯 page 只撑像播放器的
            // iframe（面积过半，或 src 带
            // txp/player）：统计/广告小 iframe
            // 一律不动，旧版见 iframe 就撑满，
            // 既白重排也可能撑出一张盖画面的
            // 纸。优酷 embed 的播放器 iframe
            // 形态不动，所以只收腾讯 page
            if(txPage()){
              var src=String(fr.src||'');
              var big=r.width*r.height
                >0.5*(window.innerWidth||1)
                  *(window.innerHeight||1);
              if(!big&&!/txp|player/i.test(src))
                return;
            }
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
          // 229 腾讯 page 只在 video 尺寸真变
          // 时发合成 resize：旧版每 1.5 秒无
          // 条件发，txp 每收到一次就整器重排，
          // 播着也常驻加压（WebContent 异常
          // 退出嫌疑之一）。爱奇艺节奏原样，
          // 它能播的形态不顺手改
          if(!B&&txPage()){
            var vr=v.getBoundingClientRect();
            var sig=Math.round(vr.width)+'x'
              +Math.round(vr.height)+'@'
              +(window.innerWidth||0)+'x'
              +(window.innerHeight||0);
            if(sig!==lastResizeSig
               &&Date.now()-lastResizeAt>800){
              lastResizeSig=sig;
              lastResizeAt=Date.now();
              window.dispatchEvent(
                new Event('resize'));
            }
          }else if(!B
              &&Date.now()-lastResizeAt>1500){
            lastResizeAt=Date.now();
            window.dispatchEvent(
              new Event('resize'));
          }
        }
      }catch(e){}
    }
    // 229 撤遮挡（画面嫌疑 A，228 真机有声
    // 黑屏头号嫌疑）：源 fillCss 九个容器选择
    // 器无条件黑底铺满 z=2147483646，任一命
    // 中不是 video 祖先就是一张黑纸；源脚本
    // 每秒把 video 链压回 9997/9998，抢 z
    // 必输，只能撤遮挡物本身。video 有数据
    // （readyState>=2）才跑——没数据时盖着的
    // 封面/播放钮是正经东西。候选两路并：画
    // 面中心 elementsFromPoint，加选择器扫
    // （pointer-events:none 的元素进不了
    // elementsFromPoint，黑纸恰好常是这类）。
    // 只藏盖住中心、面积过画面一半、不是
    // video 祖先/子孙、真不透明的：弹幕
    // canvas 和控制层背景透明，天然不误藏。
    // setImp 藏，裸开能逐条还原；藏了什么报
    // 宿主进日记（签名+z+尺寸，去重），真机
    // 还黑时分得清是黑纸没撤净还是呈现路径
    var revealSeen={};
    function elSig(el){
      try{
        var cls=String(el.className||'')
          .split(/\s+/).filter(Boolean)
          .slice(0,2).join('.');
        return String(el.tagName||'?')
          .toLowerCase()
          +(el.id?'#'+String(el.id).slice(0,24):'')
          +(cls?'.'+cls.slice(0,36):'');
      }catch(e){return '?';}
    }
    function bgAlpha(st){
      var c=String(st.backgroundColor||'');
      var m=c.match(/rgba?\(([^)]+)\)/);
      if(!m)return c&&c!=='transparent'?1:0;
      var parts=m[1].split(',');
      return parts.length>3
        ?(parseFloat(parts[3])||0):1;
    }
    function revealVideo(){
      try{
        if(!txPage()||window.__lvguoBare
           ||H.needsRelogin||loginPage())return;
        var v=null,bestArea=-1;
        document.querySelectorAll('video')
        .forEach(function(x){
          if(x.readyState<2)return;
          var r=x.getBoundingClientRect();
          var a=r.width*r.height;
          if(a>bestArea){bestArea=a;v=x;}});
        if(!v||bestArea<=0)return;
        var vr=v.getBoundingClientRect();
        var cx=vr.left+vr.width/2;
        var cy=vr.top+vr.height/2;
        var cands=[];
        function addCand(el){
          if(el&&cands.indexOf(el)<0)
            cands.push(el);}
        try{
          document.elementsFromPoint(cx,cy)
            .forEach(addCand);
        }catch(e){}
        q((H.playerSelectors||[]).concat([
          '.mod_player_section','.mod_player',
          '#video_container','.txp_player',
          '.txp_videos_container',
          '.main-player-container',
          '.main-player-wrapper',
          '.container-player','.player__container',
          'iframe','img',
          '[class*="poster"]','[class*="overlay"]',
          '[class*="mask"]','[class*="cover"]',
          '[class*="preplay"]',
          '[class*="placeholder"]',
          '[class*="loading"]'])).forEach(addCand);
        cands.forEach(function(el){
          try{
            if(el===v||el===document.body
               ||el===document.documentElement)
              return;
            // 祖先/子孙一律不碰：video 就住在
            // 里面，藏它等于藏画面本身
            if(el.contains&&el.contains(v))return;
            if(v.contains&&v.contains(el))return;
            var r=el.getBoundingClientRect();
            if(r.width*r.height<=bestArea*0.5)
              return;
            if(cx<r.left||cx>r.right
               ||cy<r.top||cy>r.bottom)return;
            var st=getComputedStyle(el);
            if(st.display==='none'
               ||st.visibility==='hidden'
               ||Number(st.opacity||1)<=0.05)
              return;
            var opaque=el.tagName==='IFRAME'
              ||el.tagName==='IMG'
              ||bgAlpha(st)>0.05
              ||(st.backgroundImage
                 &&st.backgroundImage!=='none');
            if(!opaque)return;
            var sig=elSig(el);
            // 登录/付费墙/广告层不许当黑纸藏：
            // 撤的是无内容的黑底容器，官方摆出
            // 来的墙和贴片原样留着
            if(/txp_ad|ad-container|preroll|login|pay|vip|trial/i
                .test(sig))return;
            // 文案护栏只认短文本的墙/弹窗：大容
            // 器里偶然带一句开通不算墙，黑纸该撤
            // 还得撤
            var ownText=String(el.textContent||'')
              .replace(/\s+/g,'');
            if(ownText.length<=200
               &&/登录|开通|扫码|试看/.test(ownText))
              return;
            setImp(el,'display','none');
            var key=sig+'|'+Math.round(r.width)
              +'x'+Math.round(r.height);
            if(revealSeen[key])return;
            revealSeen[key]=1;
            report('reveal','藏遮挡 '+sig
              +' z='+st.zIndex
              +' '+Math.round(r.width)+'x'
              +Math.round(r.height)
              +' bg='+String(st.backgroundColor)
              +' videoReady='+v.readyState);
          }catch(e){}});
      }catch(e){}
    }
    // 自己起 2 秒定时器，不跟原 timer 停：
    // 原 timer 选清/全屏收工后就停了，黑纸
    // 可能在换集/广告转正片时晚挂载
    setInterval(function(){
      try{revealVideo();}catch(e){}},2000);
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
      // 222 腾讯 fullscreen 已关（inline定版），
      // 这道门若还认它，hideChrome/lockScroll
      // 都没声明的 hints 会连藏边框铺满一起丢
      if(!H.hideChrome&&!H.lockScroll
         &&!H.fullscreen&&!B
         &&H.platform!=='youku'
         &&H.platform!=='tencent'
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
      // 229 藏边框静态表在场就跳过逐元素藏
      // 循环：表已经按同一名单藏了，:has 保护
      // 也在表里，再逐个改 inline 是纯重复加压
      if(H.hideChrome&&!B
         &&!window.__lvguoHideCss){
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
      bootMark('playing');
      // 迟半秒再报计时：canplay/资源首见的
      // 回调可能还没跑完，一行带齐别缺尾巴
      setTimeout(function(){
        try{reportBootTiming();}catch(e){}},600);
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
    """#

    static let hintsPart3: String = #"""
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
    var txVideoClicks=0;
    function noteBootClick(v,el,what){
      if(H.platform!=='tencent')return;
      bootClicks.push([Math.round(performance.now()),
        !!v,el?elSig(el).slice(0,40):what]);}
    function clickPlayTarget(v){
      if(playClicks>=24
         ||Date.now()-lastPlayClickAt<=1200)
        return;
      // 229 点按纪律（只腾讯 page）：无 video
      // 按 1.2 秒积极点封面没问题，video 挂
      // 载后只补点一次、再点隔 5 秒——
      // .txp_btn_play 是开关钮，初始化期间每
      // 1.2 秒反复拨有把播放器拨重启的嫌疑，
      // 起播 17.5 秒可能有一截是我们自己点的
      if(txPage()&&v&&txVideoClicks>=1
         &&Date.now()-lastPlayClickAt<5000)
        return;
      var btn=playButton();
      if(btn&&clickEl(btn)){
        playClicks++;
        if(txPage()&&v)txVideoClicks++;
        lastPlayClickAt=Date.now();
        noteBootClick(v,btn,'button');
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
          if(txPage()&&v)txVideoClicks++;
          lastPlayClickAt=Date.now();
          noteBootClick(v,hit,'center');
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
      bootMark('video');
      // 229 空 video 不调 v.play()（只腾讯
      // page）：无 src 的壳 play() 只会让官方
      // 初始化多一个竞争者，出画靠点播放目标
      // 让 txp 自己装流。爱奇艺空壳点按逻辑
      // 在下面，原样不碰
      if(txPage()&&!v.currentSrc
         &&!(v.getAttribute
             &&v.getAttribute('src'))
         &&!(v.querySelector
             &&v.querySelector('source'))){
        clickPlayTarget(v);return;}
      // 227 爱奇艺桌面页空壳：video 在场、没
      // 暂停标记，却 readyState=0 又无
      // currentSrc，旧版当「正在播」早退，播
      // 放钮永远没人点。真在播要么有数据要么
      // 有源，空壳往下走点播放目标（限流照旧）
      if(!v.paused&&!v.ended
         &&(v.readyState>=1||v.currentSrc)){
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
      if(v.paused
         ||(v.readyState<1&&!v.currentSrc))
        clickPlayTarget(v);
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
    """#

    static let hintsPart4: String = #"""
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
    // 229 txp 专用选清（只腾讯）：通用选清要
    // 菜单可见，txp 控制条播起来就淡出，档位
    // 节点永远不可见——228 真机停 480P、选清
    // 一行回报都没有，就是这么来的。新逻辑直
    // 接点 DOM 档位节点不看可见性，门控改靠
    // 档位文案本身：菜单带「登录即享/登录后/
    // 登录观看」=官方按匿名发流，一档不点（点
    // 了只弹登录框，还可能被当异常操作），35
    // 秒内复看等会话认上，到时记一行收工。认
    // 了登录从高往低试，客户端/SVIP/试看/开
    // 通/升级永不点，每档只点一次；点后盯大
    // 弹窗收口，3.5 秒后验选中档/videoHeight
    // 再定成败，失败回落下一档。日记报清点了
    // 什么、弹窗有没有、结果如何
    var txQFirstAt=0,txQBusy=false;
    var txQTried=[],txQMenuClickAt=0;
    var txQAnonSeen=false;
    function txQualityItems(){
      var items=q(H.qualityItemSelectors);
      return items.filter(function(el){
        var t=String(el.textContent||'')
          .replace(/\s+/g,'');
        return t.length>0&&t.length<=32;});
    }
    function txItemText(el){
      return String(el.textContent||'')
        .replace(/\s+/g,'').slice(0,32);
    }
    function txItemSelected(el){
      var cls=String(el.className||'')
        .toLowerCase();
      return cls.indexOf('selected')>=0
        ||cls.indexOf('active')>=0
        ||cls.indexOf('current')>=0
        ||(el.getAttribute
           &&el.getAttribute('aria-selected')
             ==='true');
    }
    function txCloseQualityPopups(){
      var found='';
      try{
        q(['[class*="dialog"]','[class*="popup"]',
           '[class*="modal"]','[class*="login"]',
           '[class*="vip"]','[class*="pay"]'])
        .forEach(function(el){
          if(found)return;
          try{
            var r=el.getBoundingClientRect();
            if(r.width<200||r.height<120)return;
            var st=getComputedStyle(el);
            if(st.display==='none'
               ||st.visibility==='hidden'
               ||Number(st.opacity||1)<=0.05)
              return;
            // 画质菜单自己也叫 popup：文案门控
            // 把它挡在外面，只收登录/开通类大框
            var t=String(el.textContent||'')
              .slice(0,300);
            if(!/登录|开通|扫码|会员|客户端/
                .test(t))return;
            if(el.querySelector
               &&el.querySelector('video'))return;
            found=elSig(el);
            var close=null;
            if(el.querySelectorAll){
              el.querySelectorAll(
                '[class*="close"],[aria-label*="关闭"],'
                +'[class*="Close"]')
              .forEach(function(c){
                if(close)return;
                var cr=c.getBoundingClientRect();
                if(cr.width>0&&cr.width<=80
                   &&cr.height>0&&cr.height<=80)
                  close=c;});
            }
            if(close)clickEl(close);
            else setImp(el,'display','none');
          }catch(e){}});
      }catch(e){}
      if(found){
        // 弹窗收口后把播放还回去：官方弹框时
        // 常顺手暂停，用户不该为选清丢播放
        try{
          var v=videoEl();
          if(v&&v.paused&&!userPaused
             &&!window.__lvguoUserPaused){
            var p=v.play();
            if(p&&p.catch)p.catch(function(){});}
        }catch(e){}
      }
      return found;
    }
    function txQualityHeightOK(label,h){
      if(!h)return false;
      var w=String(label).toLowerCase();
      if(w.indexOf('2160')>=0
         ||w.indexOf('4k')>=0)return h>=1400;
      if(w.indexOf('1440')>=0)return h>=1200;
      if(w.indexOf('1080')>=0)return h>=900;
      if(w.indexOf('720')>=0)return h>=600;
      if(w.indexOf('480')>=0)return h>=420;
      return false;
    }
    function tryTxpQuality(){
      if(qualityDone||txQBusy)return;
      // 腾讯时限放宽 120 秒（起播本身可能十几
      // 秒，通用 90 秒从脚本启动算太紧）；超时
      // 真收工置 done，不让 timer 空转到寿命尽
      if(Date.now()-qualityStartAt>120000){
        qualityDone=true;
        report('quality','txp选清120秒时限到收工'
          +(txQAnonSeen?'(菜单一直是匿名文案)':''));
        return;}
      var v=videoEl();
      var dur=v&&isFinite(v.duration)?v.duration:0;
      // 贴片广告不跑：广告的档位菜单不是正片
      // 的，点了白点还可能弹框；正片时长到了
      // 下一轮自然开跑
      if(dur>0&&dur<120)return;
      if(!txQFirstAt)txQFirstAt=Date.now();
      var items=txQualityItems();
      if(!items.length){
        // 菜单还没挂 DOM：点一次清晰度钮让 txp
        // 把菜单建出来（同样不看可见性），4 秒
        // 至多一次，不反复拨
        if(Date.now()-txQMenuClickAt>4000){
          txQMenuClickAt=Date.now();
          var btn=q(H.qualitySelectors)[0];
          if(btn)clickEl(btn);
        }
        return;
      }
      var menuText=items.map(txItemText).join('|');
      try{
        var scope=items[0].parentElement;
        if(scope)menuText+='|'+String(
          scope.textContent||'').slice(0,400);
      }catch(e){}
      if(/登录即享|登录后|登录观看/.test(menuText)){
        txQAnonSeen=true;
        if(Date.now()-txQFirstAt>35000){
          qualityDone=true;
          report('quality','txp菜单匿名文案'
            +'(登录即享类)35秒复看未变，一档没点'
            +' 档位=['+items.map(txItemText)
              .join('/').slice(0,110)+']');
        }
        return;
      }
      var labels=H.qualityLabels||[];
      for(var i=0;i<labels.length;i++){
        var label=labels[i];
        var want=String(label).replace(/\s+/g,'')
          .toLowerCase();
        // 前缀命中优先于包含：「1080P」别先抢
        // 到「臻彩1080P」那一档头上
        var cand=null;
        for(var pass=0;pass<2&&!cand;pass++){
          for(var j=0;j<items.length;j++){
            var el=items[j];
            if(txQTried.indexOf(el)>=0)continue;
            var raw=txItemText(el);
            var text=raw.toLowerCase();
            if(pass===0?text.indexOf(want)!==0
               :text.indexOf(want)<0)continue;
            // 永不点的文案：客户端专属/SVIP/试
            // 看/开通/升级，点了不是弹下载就是
            // 弹付费墙，画质不会变
            if(/客户端|SVIP|试看|开通|升级/i
                .test(raw))continue;
            var cls=String(el.className||'')
              .toLowerCase();
            if(el.disabled
               ||(el.getAttribute
                  &&el.getAttribute('aria-disabled')
                    ==='true')
               ||cls.indexOf('disabled')>=0)
              continue;
            cand=el;break;
          }
        }
        if(!cand)continue;
        if(txItemSelected(cand)){
          // 走到选中档说明更高的档要么没有、要
          // 么试过了没成，停在这里别往低点
          qualityDone=true;
          var sv=videoEl();
          report('quality','txp已在'+txItemText(cand)
            +' videoHeight='
            +(sv?(sv.videoHeight||0):0)
            +' 试过'+txQTried.length+'档');
          return;
        }
        txQTried.push(cand);
        txQBusy=true;
        qualityClickAt=Date.now();
        var clickedText=txItemText(cand);
        var clickedLabel=label;
        clickEl(cand);
        var popup='';
        setTimeout(function(){
          popup=txCloseQualityPopups();},900);
        setTimeout(function(){
          txQBusy=false;
          if(!popup)popup=txCloseQualityPopups();
          var now=txQualityItems();
          var sel=null;
          now.forEach(function(el){
            if(!sel&&txItemSelected(el))sel=el;});
          var vv=videoEl();
          var h=vv?(vv.videoHeight||0):0;
          var ok=false,why='';
          if(popup){why='弹了大弹窗已收口';}
          else if(sel
              &&txItemText(sel)===clickedText){
            ok=true;why='选中态对上';}
          else if(sel
              &&txQualityHeightOK(clickedLabel,h)
              &&txItemText(sel).toLowerCase()
                  .indexOf(String(clickedLabel)
                    .replace(/\s+/g,'')
                    .toLowerCase())>=0){
            ok=true;why='选中态+高度对上';}
          else if(!sel
              &&txQualityHeightOK(clickedLabel,h)){
            ok=true;why='无选中态可读,高度达标';}
          else if(!sel&&!h){
            ok=true;
            why='无选中态无高度可验,认点击生效'
              +'(不盲目回落低档)';}
          else{why='没验过,回落下一档';}
          report('quality','txp点了'+clickedText
            +'(档'+clickedLabel+') 结果='
            +(ok?'成':'不成')+' '+why
            +' 选中='+(sel?txItemText(sel):'无')
            +' videoHeight='+h
            +(popup?' 弹窗='+popup:''));
          if(ok)qualityDone=true;
        },3500);
        return;
      }
      // 名单里的档都试完/都不可点
      qualityDone=true;
      var fv=videoEl();
      report('quality','txp档位试完无可点'
        +' 试过'+txQTried.length+'档 档位=['
        +items.map(txItemText).join('/')
          .slice(0,90)+'] videoHeight='
        +(fv?(fv.videoHeight||0):0));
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
      // 229 腾讯分流 txp 专用选清（不看可见
      // 性）；起播满 6 秒起跑这道门两边共用
      if(H.platform==='tencent'){
        tryTxpQuality();return;}
      // 轮次只数真点了菜单的尝试（181）：旧
      // 版每 400ms 空转也计数，12 轮 5 秒就
      // 收工，菜单晚挂载永远选不上；改 90
      // 秒时限 + 30 次真尝试双上限
      if(qualityDone||qualityRounds>=30)return;
      // 229 选清超时补 done：旧版只是 return，
      // qualityDone 永远假，timer 空转到寿命尽
      if(Date.now()-qualityStartAt>90000){
        qualityDone=true;return;}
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
      // 210 优酷彻底不进系统播放器，222 腾讯
      // 照走：embed/page/lite 都只网页播，操控
      // 走宿主底栏。爱奇艺不进这支，形态不动。
      // 模板里优酷的铺满/observer 专属分支不
      // 跟着扩，这里只扩自动全屏这一层
      if(H.platform==='youku'
         ||H.platform==='tencent'){
        fsDone=true;return;}
      if(B){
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
      // 229 起播满 20 秒停 applyCSS observer
      // （只腾讯 page）：画面定型后 txp 的弹
      // 幕/控件 DOM 变动不该再触发全量样式
      // 干预，晚挂载边框靠源静态表和藏边框
      // 表兜。原 timer 的 applyCSS 也早在
      // slow 档停了，这一步补的是 observer
      if(txPage()&&playingAt&&!obsRetired
         &&Date.now()-playingAt>20000){
        obsRetired=true;stopObserver();}
      // embed 只前 10 轮 applyCSS（191
      // #487）：铺满定型后不再每 400ms
      // 改 txp 播放器样式防重排循环。
      // 229 腾讯 page 未起播同理收节奏：前
      // 10 轮全跑抢定型，之后每 2 秒一轮，
      // tryPlay 保持 400ms 不拖起播
      var txSlowCss=txPage()&&!wasPlaying
        &&tick>10&&tick%5!==0;
      if(!slow&&!txSlowCss&&(!B||tick<=10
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

    static let hintsTemplate: String = [
        hintsPart1, hintsPart2,
        hintsPart3, hintsPart4
    ].joined(separator: "\n")
}
