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
function posDur(deferTrial){
  var pos=0,dur=0;
  try{
    var vs=document.querySelectorAll('video');
    for(var i=0;i<vs.length;i++){
      var d=vs[i].duration;
      if(d&&isFinite(d)&&d>dur){
        dur=d;pos=vs[i].currentTime||0;}
    }
  }catch(e){}
  // 229 2 秒进度轮询先查时长再扫试看文案：
  // 时长不够正片时回报本来就发不出去，
  // trialHere 的 innerText 扫描纯白逼布局。
  // 截流候选回报不传 deferTrial，判据不变
  return {pos:pos,dur:dur,
    trial:(deferTrial&&dur<=100)
      ?false:trialHere()};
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
    var pd=posDur(true);
    if(pd.dur>100&&Math.abs(pd.pos-lastTimePos)>1){
      lastTimePos=pd.pos;
      window.webkit.messageHandlers.lvguoStream.postMessage(
        {event:'time',pos:pd.pos,dur:pd.dur,
         trial:!!pd.trial,
         base:String(location.href||'').slice(0,512)});
    }
  }catch(e){}
},2000);
var adTick=0;
setInterval(function(){
  try{
    // 229 无 video/无数据降频（纯减负，判据
    // 不变）：页面还没挂播放器或 video 还是
    // 空壳时，每 300ms 扫广告文案扫不出任何
    // 东西，降到 3 秒一轮；已静音广告期间不
    // 降频，广告结束要及时放声
    adTick++;
    if(!adMuted){
      var anyData=false;
      var avs=document.querySelectorAll('video');
      for(var ai=0;ai<avs.length;ai++){
        if(avs[ai].readyState>=1
           ||avs[ai].currentSrc){anyData=true;break;}
      }
      if(!anyData&&adTick%10!==0)return;
    }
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
/// 页面内容；约1秒一跳喂宿主控件（222，
/// 历史回写节流在宿主侧），暂停/结束补报
enum WebProgressScript {
    static let source: String = #"""
(function(){
try{
if(window.__lvguoProgressHook)return;
window.__lvguoProgressHook=true;
var lastSent=0,lastPos=-1,playingSent=false;
var wantRate=0;
var trialCache=false,trialCacheAt=0;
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
  // 222 进度加密到约1秒后试看扫描不能跟着
  // 每秒跑（innerText 逼布局）：结果缓存4秒，
  // 试看标记本来就不是秒级变化的东西
  var nowT=Date.now();
  if(nowT-trialCacheAt<4000)return trialCache;
  trialCacheAt=nowT;trialCache=trialScan();
  return trialCache;
}
function trialScan(){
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
    // 222 约1秒一跳（旧版位置动满4秒才报，
    // 宿主底栏进度一跳一跳）：900ms 节流，
    // 暂停/结束/回执照常 force。日记不刷屏
    // 靠宿主侧（进度只记首达、历史回写仍按
    // 4秒位置变化节流），这里加密只喂控件
    if(!force&&now-lastSent<900)return;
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
// 222 timeupdate 在 WKWebView 里频率不稳，
// 在播时每秒补一跳，底栏走秒不跳秒；暂停不发
setInterval(function(){
  try{
    var v=bestVideo();
    if(v&&!v.paused)send('time',false);
  }catch(e){}
},1000);
// 229 seek 串行化+缓冲回报：旧版 seekBy/
// seekFrac 直接写 currentTime，连拖几次就
// 有几个远跳同时在途，txp 拉流层被叠着打，
// 228 真机拖到 14:40 后无声、WebContent 异
// 常退出就在这个窗口。现一次在途、只留最
// 新目标，seeked/canplay 清在途再发留下的
// 那个；8 秒没确认发 seekStall 让宿主知道
// 这跳没落。事件带 pos/target/ready/
// buffered 段，进程真死了日记里有最后一跳
// 的完整现场。远跳前不 pause——官方播放器
// 自己处理缓冲态，我们先暂停再跳会多一个
// 状态竞争
var seekInFlight=false,seekPending=null;
var seekVideo=null,seekTarget=0,seekTimer=null;
function bufferedText(v){
  try{
    var out=[];
    for(var i=0;i<v.buffered.length&&i<6;i++){
      out.push(Math.round(v.buffered.start(i))
        +'-'+Math.round(v.buffered.end(i)));}
    return out.length?out.join(','):'无';
  }catch(e){return '无';}
}
function seekEvent(event,v,target){
  try{
    window.webkit.messageHandlers.lvguoProgress
      .postMessage({event:event,
        pos:v.currentTime||0,
        dur:isFinite(v.duration)?v.duration:0,
        seekEnd:seekEndOf(v),
        paused:!!v.paused,
        rate:v.playbackRate||1,
        trial:trialHere(),
        target:target,ready:v.readyState,
        buffered:bufferedText(v)});
  }catch(e){}
}
function seekSettle(event){
  if(!seekInFlight)return;
  seekInFlight=false;
  if(seekTimer){clearTimeout(seekTimer);
    seekTimer=null;}
  if(seekVideo)seekEvent(event,seekVideo,seekTarget);
  var next=seekPending;
  seekPending=null;seekVideo=null;
  if(next)doSeek(next.v,next.t);
}
function doSeek(v,t){
  var dur=isFinite(v.duration)?v.duration:0;
  if(t<0)t=0;
  if(dur>0&&t>dur-0.5)t=dur-0.5;
  if(seekInFlight){
    seekPending={v:v,t:t};return;}
  seekInFlight=true;seekVideo=v;seekTarget=t;
  seekEvent('seekStart',v,t);
  try{v.currentTime=t;}catch(e){}
  seekTimer=setTimeout(function(){
    seekSettle('seekStall');},8000);
}
document.addEventListener('seeked',function(e){
  if(seekInFlight&&e.target===seekVideo)
    seekSettle('seekDone');
},true);
document.addEventListener('canplay',function(e){
  if(seekInFlight&&e.target===seekVideo
     &&Math.abs((e.target.currentTime||0)
       -seekTarget)<=15)
    seekSettle('seekDone');
},true);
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
          // 连按快进以最新目标为基准，不以还没
          // 跳到的 currentTime 为基准，不然串
          // 行化会把连按吞成一跳
          var base=seekPending?seekPending.t
            :(seekInFlight?seekTarget
              :(v.currentTime||0));
          doSeek(v,base+arg);
        }else if(cmd==='seekFrac'
                 &&isFinite(arg)&&dur>0){
          var f=Math.min(1,Math.max(0,arg));
          doSeek(v,Math.max(0,f*dur));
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

/// 页面诊断探针（222 B 路日志补齐）：每 frame 装
/// （腾讯 txp/优酷播放器常在子 frame，主框架探针
/// 读不到跨域内层，216 的画质自动选清没回报过
/// 就是这个嫌疑）。宿主发 lvguoDiagReq:<kind>:<id>，
/// 各 frame 自查并转发子 frame，结果经 lvguoDiag
/// 回宿主，宿主按 id 收齐再记日记/决定切线。
/// 只读：不点击、不改页面、不藏登录入口和试看
/// 限制；报错文案截断后交宿主再脱敏
enum WebDiagnosticsScript {
    static func source(hints: WebNativeHints?) -> String {
        var payload: [String: Any] = [:]
        payload["q"] = hints?.qualitySelectors ?? []
        payload["qi"] = hints?.qualityItemSelectors ?? []
        let json: String
        if let data = try? JSONSerialization.data(
            withJSONObject: payload),
           let text = String(
            data: data, encoding: .utf8) {
            json = text
                .replacingOccurrences(
                    of: "</", with: "<\\/")
        } else {
            json = "{\"q\":[],\"qi\":[]}"
        }
        return template.replacingOccurrences(
            of: "__DIAG_JSON__", with: json)
    }

    private static let template: String = #"""
(function(){
try{
if(window.__lvguoDiagHook)return;
window.__lvguoDiagHook=true;
var H=__DIAG_JSON__;
var seenReq={};
function post(o){try{
  window.webkit.messageHandlers.lvguoDiag
    .postMessage(o);}catch(e){}}
function clean(t){
  return String(t||'').replace(/\s+/g,' ').trim();}
function visible(el){
  try{
    var r=el.getBoundingClientRect();
    if(r.width<=0||r.height<=0)return false;
    var st=getComputedStyle(el);
    return st.display!=='none'
      &&st.visibility!=='hidden'
      &&parseFloat(st.opacity||'1')>0.05;
  }catch(e){return false;}
}
function frameInfo(){
  return {main:(window.top===window),
    host:(location.hostname||'')};
}
// 官方报错/付费墙文案：只收可见短文案，按
// 错误码>不支持/加密>播放失败类>试看/开通>下载
// 排序，下载横幅不抢错误码的位置。子串去重
// 防父子元素同一句话报三遍
var ERR=/(错误码|不支持|加密播放|播放失败|无法播放|内容已下线|视频不存在|页面不存在|访问受限|系统繁忙|试看|开通|下载)/;
function errScore(t){
  if(/错误码/.test(t))return 100;
  if(/不支持|加密播放/.test(t))return 90;
  if(/播放失败|无法播放|已下线|不存在|受限|繁忙/
     .test(t))return 80;
  if(/试看|开通/.test(t))return 50;
  return 10;
}
// 命中文案常只是半句（#556/#558 爱奇艺恒报
// 「试看6分钟，看完整版请」）：后半句在兄弟
// 按钮里，父容器子节点多/太长又被上面的过滤
// 挡掉。不是截断长度的问题，那行才 12 字。
// 这里只沿最近三层祖先补紧跟在命中处后面的
// 一小段，且后段开头得有动作词（登录/打开/
// 开通/下载/App…）才收——「请」后面是登录
// 还是去 App，正是分清死会话和 m 站形态的
// 那半句；推荐/选集/评论这类一出现就截住，
// 不把整页往日记里搬。账号类清洗仍在宿主
// sanitizedPageText，这里不读头像/昵称节点
function withWallContext(el,t){
  try{
    var need=/(请先|请|需要|需|，|,|：|:|、)$/
        .test(t)
      ||(/(试看|开通)/.test(t)&&t.length<=60);
    if(!need)return t;
    var node=el;
    for(var d=0;d<3&&node&&node.parentElement;d++){
      node=node.parentElement;
      // 祖先已经是整页量级就别读 innerText
      // （强制布局贵，上下文也必然是噪声）
      if((node.textContent||'').length>3000)continue;
      var txt=clean(node.innerText||'');
      var at=txt.indexOf(t);
      if(at<0)continue;
      var after=txt.slice(at+t.length)
        .replace(/^[\s|·>》]+/,'');
      if(after.length<2)continue;
      var stop=after.search(
        /相关推荐|为你推荐|猜你喜欢|选集|剧集列表|评论|简介|演职|热播|榜单/);
      if(stop===0)continue;
      if(stop>0)after=after.slice(0,stop);
      after=after.slice(0,40).trim();
      // 后段开头没动作词多半是无关邻居，宁可
      // 只要原句，也不拼一句假上下文误导判读
      if(!/(登录|打开|开通|下载|App|APP|客户端|会员|观看|完整版|重试|刷新|返回|VIP|注册|扫码)/
           .test(after.slice(0,24)))continue;
      return t+' '+after;
    }
  }catch(e){}
  return t;
}
function errorSnippets(){
  var out=[],seen={};
  try{
    var els=document.querySelectorAll(
      'div,span,p,h1,h2,h3,a,button,li,em,strong');
    for(var i=0;i<els.length&&i<5000;i++){
      var el=els[i];
      if(el.children&&el.children.length>4)continue;
      var raw=el.textContent||'';
      if(raw.length<4||raw.length>240)continue;
      if(!ERR.test(raw))continue;
      if(!visible(el))continue;
      var t=clean(el.innerText||raw);
      if(t.length<4||!ERR.test(t))continue;
      if(t.length>180){
        // 单元素太长旧版整条丢：截命中处附近，
        // 错误码/试看那句别陪着长容器一起没
        var mm=t.match(ERR);
        var mat=mm?t.indexOf(mm[0]):0;
        t=clean(t.slice(Math.max(0,mat-30),
          mat+140));
      }
      t=withWallContext(el,t).slice(0,220);
      if(seen[t])continue;
      seen[t]=1;out.push(t);
      if(out.length>=40)break;
    }
  }catch(e){}
  if(!out.length){
    // 兜底：正文可见文本里截命中处附近一小段
    try{
      var body=clean(document.body
        ?document.body.innerText:'');
      var m=body.match(ERR);
      if(m){
        var at=body.indexOf(m[0]);
        out.push(clean(body.slice(
          Math.max(0,at-40),at+100)));
      }
    }catch(e){}
  }
  out.sort(function(a,b){
    var d=errScore(b)-errScore(a);
    return d!==0?d:b.length-a.length;});
  var kept=[];
  for(var j=0;j<out.length&&kept.length<4;j++){
    var dup=false;
    for(var k=0;k<kept.length;k++){
      if(kept[k].indexOf(out[j])>=0
         ||out[j].indexOf(kept[k])>=0){
        dup=true;break;}
    }
    if(!dup)kept.push(out[j]);
  }
  return kept;
}
// 登录钮观察（保守）：可见、文案整段就是登录
// 入口的可点元素才算。旧版只认「登录/立即
// 登录」，爱奇艺试看墙的按钮若写「登录观看/
// 登录/注册」就永远凑不成强轮（#556/#558 一条
// 观察没报）；补这几个整段等值的入口文案，
// 仍不做子串匹配——简介/评论里带登录二字的
// 长文案进不来，可点与尺寸门槛也没放宽。
// 页头被藏边框藏掉时看不见就不报，宁漏不误
function loginButtonSeen(){
  try{
    if(document.querySelector(
       'input[type="password"]'))return false;
    var els=document.querySelectorAll(
      'a,button,div,span,li');
    for(var i=0;i<els.length&&i<5000;i++){
      var el=els[i];
      var t=clean(el.textContent||'')
        .replace(/ /g,'');
      if(['登录','立即登录','去登录','登录/注册',
          '登录注册','登录观看','登录后观看',
          '立即登录观看','登录看全集']
          .indexOf(t)<0)continue;
      if(!visible(el))continue;
      var r=el.getBoundingClientRect();
      if(r.width>200||r.height>90)continue;
      var cls=String(el.className||'');
      var clickable=el.tagName==='A'
        ||el.tagName==='BUTTON'
        ||/login|sign/i.test(cls)
        ||el.getAttribute('role')==='button'
        ||getComputedStyle(el).cursor==='pointer';
      if(clickable)return true;
    }
  }catch(e){}
  return false;
}
// 已登录证据（头像/个人中心）：给裁决侧一票
// 否决用，页头慢渲染时登录钮会先闪一下，
// 头像随后出来就能把误判掐掉。只认头像类
// 节点和明确文案，「我的」这种导航词不算
// 228 出处：判据本身没动（认哪些节点、尺寸门槛
// 与 227 逐字同），但回报不再只有一个布尔。腾讯
// 桌面页评论区一排头像也能命中图片路，日记只记
// 「头像=有」分不清是页头真登录还是评论头像一票
// 否决了登录钮。现在带路（图片/文案）、命中总数、
// 最靠上那颗的 class 片段与位置：页头头像文档 y
// 贴着 0，评论头像在正文下几百上千像素，一眼分开。
// class 只留标识字符截 60，昵称/头像地址不读
function classFrag(el){
  try{
    var c=String(el.className||'')+' '+String(el.id||'');
    return c.replace(/[^A-Za-z0-9_\- ]/g,' ')
      .replace(/\s+/g,' ').trim().slice(0,60)||'无class';
  }catch(e){return '无class';}
}
function loggedInEvidence(){
  var hits=[];
  try{
    var imgs=document.querySelectorAll(
      'img,[class*="avatar"],[class*="Avatar"],'
      +'[class*="headimg"],[class*="user_face"],'
      +'[class*="mod_user"] img');
    for(var i=0;i<imgs.length&&i<300;i++){
      var el=imgs[i];
      var tag=String(el.className||'')+' '
        +String(el.id||'')+' '
        +String(el.getAttribute
          &&el.getAttribute('alt')||'');
      if(!/avatar|headimg|user_face|face|头像/i
           .test(tag))continue;
      if(!visible(el))continue;
      var r=el.getBoundingClientRect();
      if(r.width>=16&&r.width<=120
         &&r.height>=16&&r.height<=120){
        hits.push({via:'图片',cls:classFrag(el),
          y:Math.round(r.top),
          docY:Math.round(r.top+(window.scrollY||0)),
          w:Math.round(r.width),h:Math.round(r.height)});
      }
    }
    var els=document.querySelectorAll(
      'a,button,div,span,li');
    for(var j=0;j<els.length&&j<5000;j++){
      var t=clean(els[j].textContent||'')
        .replace(/ /g,'');
      if(t==='个人中心'||t==='退出登录'
         ||t==='切换账号'||t==='我的账号'){
        if(visible(els[j])){
          var rr=els[j].getBoundingClientRect();
          hits.push({via:'文案:'+t,cls:classFrag(els[j]),
            y:Math.round(rr.top),
            docY:Math.round(rr.top+(window.scrollY||0)),
            w:Math.round(rr.width),
            h:Math.round(rr.height)});
        }
      }
    }
  }catch(e){}
  if(!hits.length)return {seen:false,detail:'无'};
  // 最靠上那颗作代表：页头头像在场时它必然排第一，
  // 只有评论头像时代表的 docY 就会大得藏不住
  hits.sort(function(a,b){return a.docY-b.docY;});
  var top=hits[0];
  return {seen:true,
    detail:'共'+hits.length+'颗 最靠上='+top.via
      +' class='+top.cls
      +' y='+top.y+' 文档y='+top.docY
      +' '+top.w+'x'+top.h};
}
function pageProbe(){
  var errs=errorSnippets();
  var pay=errs.filter(function(t){
    return /试看|开通/.test(t);});
  var o=frameInfo();
  o.errors=errs;
  o.paywall=pay;
  // 试看墙专属标记（「试看6分钟」这类带时长/
  // 已结束的），跟泛付费墙分开报：爱奇艺强轮
  // 只认它，活会话非 VIP 页上的「开通会员」
  // 横幅不算试看墙，裁决侧拿它收紧判据
  o.trialWall=errs.some(function(t){
    return /试看\s*\d|试看已?结束|试看时间|只能试看|免费试看/
      .test(t);});
  o.loginBtn=loginButtonSeen();
  var ev=loggedInEvidence();
  o.loggedIn=ev.seen;
  o.loggedInDetail=ev.detail;
  o.password=!!document.querySelector(
    'input[type="password"]');
  return o;
}
function bestVideo(){
  var vs=document.querySelectorAll('video');
  var best=null,score=-1;
  for(var i=0;i<vs.length;i++){
    var v=vs[i];
    var r=v.getBoundingClientRect();
    var s=Math.max(0,r.width)*Math.max(0,r.height)
      +(v.videoHeight?1e10:0)+(v.paused?0:1e9);
    if(s>score){score=s;best=v;}
  }
  return best;
}
function isSelected(el){
  var cls=String(el.className||'').toLowerCase();
  return /(selected|active|current|checked)/
      .test(cls)
    ||(el.getAttribute
       &&el.getAttribute('aria-selected')==='true');
}
// 画质探针（只读不点菜单）：菜单钮命中哪个
// 声明选择器、档位文案在 DOM 里有没有（菜单
// 没展开时档位常是隐藏节点，照读 textContent
// 并另记可见数）、选中档、videoHeight
function qualityProbe(){
  var o=frameInfo();
  var v=bestVideo();
  o.videoHeight=v?(v.videoHeight||0):0;
  o.videoWidth=v?(v.videoWidth||0):0;
  o.hasVideo=!!v;
  o.btnSelector='';o.btnVisible=false;o.btnText='';
  var sels=H.q||[];
  for(var i=0;i<sels.length&&!o.btnSelector;i++){
    try{
      var els=document.querySelectorAll(sels[i]);
      if(!els.length)continue;
      o.btnSelector=sels[i];
      var pick=els[0];
      for(var j=0;j<els.length;j++){
        if(visible(els[j])){pick=els[j];break;}
      }
      o.btnVisible=visible(pick);
      o.btnText=clean(pick.textContent||'')
        .slice(0,24);
    }catch(e){}
  }
  if(!o.btnSelector){
    try{
      var cands=document.querySelectorAll(
        'button,div,span,a,li');
      for(var c=0;c<cands.length&&c<5000;c++){
        var ct=clean(cands[c].textContent||'');
        if(ct.length>0&&ct.length<=12
           &&/清晰度|画质/.test(ct)
           &&visible(cands[c])){
          o.btnSelector='通用文案';
          o.btnVisible=true;o.btnText=ct;break;}
      }
    }catch(e){}
  }
  var items=[],seenText={},itemSel='';
  var isels=H.qi||[];
  for(var a=0;a<isels.length;a++){
    try{
      var nodes=document.querySelectorAll(isels[a]);
      if(nodes.length&&!itemSel)itemSel=isels[a];
      for(var b=0;b<nodes.length;b++){
        var t=clean(nodes[b].textContent||'');
        if(!t||t.length>30||seenText[t])continue;
        seenText[t]=1;
        items.push({text:t,
          selected:isSelected(nodes[b]),
          visible:visible(nodes[b])});
        if(items.length>=12)break;
      }
    }catch(e){}
    if(items.length>=12)break;
  }
  if(!items.length){
    try{
      var scopes=document.querySelectorAll(
        'li,button,div,span,a');
      for(var d=0;d<scopes.length&&d<5000;d++){
        if(items.length>=12)break;
        var gt=clean(scopes[d].textContent||'');
        if(!gt||gt.length>16||seenText[gt])continue;
        if(!/(4K|臻彩|蓝光|2160|1440|1080|超清|720|高清|480|360|流畅|标清)/
            .test(gt))continue;
        if(scopes[d].children
           &&scopes[d].children.length>2)continue;
        seenText[gt]=1;
        items.push({text:gt,
          selected:isSelected(scopes[d]),
          visible:visible(scopes[d])});
      }
      if(items.length)itemSel='通用文案';
    }catch(e){}
  }
  o.itemSelector=itemSel;
  o.items=items;
  return o;
}
window.addEventListener('message',function(e){
  try{
    if(typeof e.data!=='string'
       ||e.data.indexOf('lvguoDiagReq:')!==0)
      return;
    var parts=e.data.split(':');
    var kind=parts[1]||'',id=parts[2]||'';
    if(!id||seenReq[id])return;
    seenReq[id]=1;
    document.querySelectorAll('iframe')
      .forEach(function(fr){
        try{fr.contentWindow.postMessage(
          e.data,'*');}catch(err){}
      });
    var o=(kind==='quality')
      ?qualityProbe():pageProbe();
    o.kind=kind;o.id=id;
    post(o);
  }catch(err){}
});
// 全屏进出（222）：inline 平台本应被封堵，
// 爱奇艺走系统全屏，日志两边都记，行为不变。
// video 事件走捕获，document 事件补网页全屏
function fs(detail){
  var o=frameInfo();
  o.kind='fullscreen';o.detail=detail;post(o);
}
document.addEventListener('webkitbeginfullscreen',
  function(){fs('进系统全屏');},true);
document.addEventListener('webkitendfullscreen',
  function(){fs('退系统全屏');},true);
document.addEventListener('webkitpresentationmodechanged',
  function(e){
    var m=(e.target&&e.target.webkitPresentationMode)
      ||'';
    fs('呈现模式='+m);
  },true);
document.addEventListener('fullscreenchange',
  function(){
    fs(document.fullscreenElement
      ?'进网页全屏':'退网页全屏');});
document.addEventListener('webkitfullscreenchange',
  function(){
    fs(document.webkitFullscreenElement
      ?'进网页全屏(webkit)':'退网页全屏(webkit)');});
}catch(e){}
})();
"""#
}
