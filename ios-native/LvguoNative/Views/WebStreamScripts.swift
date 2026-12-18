import Foundation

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

    private static let template: String = #"""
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
    static let source: String = #"""
(function(){
try{
if(window.__lvguoProgressHook)return;
window.__lvguoProgressHook=true;
var lastSent=0,lastPos=-1,playingSent=false;
var wantRate=0;
function bestVideo(){
  // 208 在播+可见面积优先，不再只认最长
  // （暂停预览/残留长video抢命令与回报）
  var vs=document.querySelectorAll('video');
  var best=null,bestScore=-1;
  for(var i=0;i<vs.length;i++){
    var v=vs[i],d=v.duration;
    if(!d||!isFinite(d))continue;
    var r=v.getBoundingClientRect();
    var area=Math.max(0,r.width)*Math.max(0,r.height);
    var score=area+(d>60?1e13:0)
      +(v.paused?0:1e12)+Math.min(d,1e6);
    if(score>bestScore){bestScore=score;best=v;}
  }
  return best;
}
function seekEndOf(v){
  try{
    if(v.seekable&&v.seekable.length)
      return v.seekable.end(v.seekable.length-1);
  }catch(e){}
  return 0;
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
        seekEnd:seekEndOf(v),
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
        var vr=v?v.getBoundingClientRect():null;
        var vArea=vr?vr.width*vr.height:0;
        var mine=v&&dur>60
          &&(!v.paused||vArea>40000);
        if(!mine){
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
        // 208 回执+只留350ms回报，断seek回环
        try{window.webkit.messageHandlers
          .lvguoProgress.postMessage(
          {event:'ctlAck',pos:v.currentTime||0,
           dur:dur,seekEnd:seekEndOf(v),
           paused:!!v.paused,
           rate:v.playbackRate||1,trial:trialHere(),
           cmd:cmd});}catch(err){}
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
