// 磁力聚合源 v1.0.5（绿果模块）
 // 1.0.5 审计修复：成人漏放(SSIS/FC2/Hentai/里番等默认搜索过滤、章节/
 // 取流透传adult)、补图回写sid封面不进详情丢、Remux预留补图预算、
 // DEADLINE各入口finally复位、字幕/音轨/DD规格补全、大体积流量警告与
 // 60GB不自动选、稀疏搜索软截止、suggestions轻量单源、错图门槛收紧
 // (去停用词/短标题全词命中)、补图失败不缓存7天(成功7天/无结果12时/
 // 出错不缓存,缓存键v2)、private种子不加公共tracker(保留原私有tracker)。
 // 1.0.4 元数据适配：从发布标题解析并显示分辨率/原盘Remux/杜比视界/
 // HDR10+/HDR/杜比全景声/TrueHD/DTS:X/声道/编码HEVC·AVC·AV1/10bit/
 // 帧率/字幕语言/版本(IMAX·导演剪辑)/年份，进 tags+remark+简介规格行；
 // YTS 带回评分/类型/时长/语言/背景图进 score/tags/backdrop，详情经
 // sourceId 透传不丢；原盘分类与详情也补封面（预算内、成人不补）。
 // 解析不到不标假规格。
 // 1.0.3 首页超时预算：宿主模块调用上限 60 秒，旧版 all 首页
 // yts(5 镜像串行)+apibay+nyaa+knaben 四源串行、单请求 12 秒，
 // 再加补图 10 条串行维基，最坏远超 60 秒被宿主掐断
 // （日记 #827 magnetagg/all 首页模块响应超时）。改总预算
 // 45 秒：单请求封顶 8 秒且不超过剩余预算，预算不足跳过
 // 后续源/补图，已有条目先返回不整页超时。magnet 补 HTTP
 // tracker（TCP announce，UDP 被拦时唯一找节点通道）。
// 1.0.1：分类改大类（全部/电影/剧集/动漫，不再按来源分、PanSou/荐片空分类去掉，
// 来源名写进条目备注区分）；首页有海报的排前面（大图不再灰）；无海报条目按
// 清洗后片名串行补维基海报（缓存7天、片名对不上不贴、成人不补）；标题清洗
// 发布组/编码/画质后缀只留片名+集号+年份，原名留简介。
// PanSou/荐片/Knaben/海盗湾(apibay)/Nyaa/Jackett/YTS 七个磁力影视来源聚合为一个源：
// 串行逐源搜索不并发刷线、infohash 去重、做种数排序；某源 403/429 立刻熔断该源
// 30 分钟不重试；缓存分级 列表18分/搜索与详情15分/取流30分；画质只标标题里
// 实际解析到的 2160/1080/720/480，解析不到标「磁力」不标假画质。
// 成人分类单独一条 adult:true 标记供宿主门控（宿主成人解锁后才露），默认搜索/
// 列表一律过滤成人内容，不默认展示。
// PanSou/荐片/Jackett 为可配置线路：地址读 host.cache 的 magnetagg-config
// （{pansouBase,jianpianBase,jackettBase,jackettKey}，或单键
// magnetagg-pansou-base 等），没配就跳过该源不报错。自定义域名需宿主 hosts 放行。
// detail 章节 videoUrl=magnet 链接，resolveMedia 返回 type:"magnet"，
// 边下边播由宿主 BT 引擎负责。Rhino 安全：纯 var/function。
var UA="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36";
var PROVIDERS=[
 {key:"pansou",name:"PanSou"},
 {key:"jianpian",name:"荐片"},
 {key:"knaben",name:"Knaben"},
 {key:"apibay",name:"海盗湾"},
 {key:"nyaa",name:"Nyaa"},
 {key:"jackett",name:"Jackett"},
 {key:"yts",name:"YTS"},
 {key:"bitsearch",name:"BitSearch"},{key:"bt4g",name:"BT4G"},
 {key:"dmhy",name:"动漫花园"},{key:"tosho",name:"AnimeTosho"}
];
var TRACKERS=["http://tracker.opentrackr.org:80/announce","http://tracker.dler.org:80/announce","http://tracker.opentrackr.org:1337/announce","http://tracker.bittor.pw:1337/announce",
 "http://tracker.dler.org:6969/announce","udp://tracker.opentrackr.org:1337/announce","udp://open.stealth.si:80/announce",
 "udp://tracker.torrent.eu.org:451/announce","udp://tracker.bittor.pw:1337/announce",
 "udp://public.popcorn-tracker.org:6969/announce","udp://tracker.dler.org:6969/announce",
 "udp://exodus.desync.com:6969/announce","udp://open.demonii.com:1337/announce",
 "udp://tracker.openbittorrent.com:6969/announce","udp://tracker.coppersurfer.tk:6969/announce",
 "udp://tracker.leechers-paradise.org:6969/announce","udp://tracker.internetwarriors.net:1337/announce",
 "udp://tracker.zer0day.to:1337/announce","udp://tracker.torrentbay.to:6969/announce",
 "udp://tracker.moeking.me:6969/announce","udp://tracker.tiny-vps.com:6969/announce",
 "udp://tracker.skyts.net:6969/announce","udp://tracker.nyaa.vc:6969/announce",
 "udp://tracker.nekobt.to:6969/announce","udp://tracker.bitsearch.to:1337/announce"];
var YTS_HOSTS=["https://movies-api.accel.li","https://yts.pw","https://yts.mx",
 "https://yts.am","https://yts.lt"];
function textOf(v){return v===undefined||v===null?"":String(v);}
function numOf(v){var n=Number(v);return isFinite(n)?n:0;}
function isRecord(v){return !!v&&typeof v==="object"&&!Array.isArray(v);}
function enc(v){return encodeURIComponent(textOf(v));}
function cacheGet(k){try{var r=host.cacheGet(k);if(!r)return null;
 if(typeof r!=="string")return r;try{return JSON.parse(r);}catch(e){return r;}}catch(e2){return null;}}
function cacheSet(k,v,ttl){try{host.cacheSet(k,JSON.stringify(v),ttl);}catch(e){}}
function stateGet(k){var v=cacheGet(k);if(v)return v;
 try{var s=host.loadState(k);return s?(typeof s==="string"?JSON.parse(s):s):null;}catch(e){return null;}}
function config(){var c=stateGet("magnetagg-config");return isRecord(c)?c:{};}
// 可配置线路地址：magnetagg-config 字段优先，其次单键 cache；没配返回 ""（跳过不报错）
function baseOf(field,cacheKey){
 var b=textOf(config()[field]||cacheGet(cacheKey)||"").replace(/^\s+|\s+$/g,"").replace(/\/+$/,"");
 return /^https?:\/\//i.test(b)?b:"";
}
function providerOf(key){for(var i=0;i<PROVIDERS.length;i++)if(PROVIDERS[i].key===key)return PROVIDERS[i];return null;}
function isAdult(s){return /xxx|porn|adult|hentai|\bfc2\b|fc2[-_ ]?ppv|\bssis\b|ssis[-_ ]?\d|\bipx[-_ ]?\d|ipzz|\bmide[-_ ]?\d|\babp[-_ ]?\d|伦理|福利|成人|情色|里番|裏番|18禁|无码|有码|エロ|アダルト/i.test(textOf(s));}
function health(){return cacheGet("magnetagg-health")||{};}
function saveHealth(h){cacheSet("magnetagg-health",h,86400000);}
function circuitOpen(key){var s=health()[key];return !!(s&&s.until&&s.until>Date.now());}
function markOk(key){var h=health();if(h[key]){delete h[key];saveHealth(h);}}
function markFail(key,circuit){var h=health(),s=h[key]||{fail:0};s.fail=numOf(s.fail)+1;
 if(circuit)s.until=Date.now()+1800000;h[key]=s;saveHealth(h);} // 403/429 熔断30分钟
// 总预算截止时刻（catalogPage/search 入口设置，宿主 60 秒
// 上限内留 15 秒余量）；0=无预算（详情/取流单请求照旧 12 秒）
var DEADLINE=0;
function budgetLeft(){return DEADLINE?DEADLINE-Date.now():999999;}
function rawFetch(key,method,url,headers,body){
 if(circuitOpen(key))throw new Error(key+"冷却中");
 var cap=DEADLINE?Math.min(8000,budgetLeft()-500):12000;
 if(cap<1200)throw new Error(key+"预算不足跳过");
 var resp;try{resp=host.fetch({method:method,url:url,headers:headers||{"User-Agent":UA},
  body:body||null,binary:false,anyStatus:true,followRedirects:true,timeoutMs:cap,limit:8388608});}catch(e){markFail(key,true);throw e;} // #833超时熔断30分防刷屏
 var st=resp&&(resp.status||resp.statusCode);
 if(st===403||st===429){markFail(key,true);throw new Error(key+"暂时繁忙");}
 var b=resp?(resp.body!==undefined?resp.body:resp.data):"";
 if(!b||st>=400){markFail(key,false);throw new Error(key+"无响应 HTTP "+(st||0));}
 markOk(key);return typeof b==="string"?b:"";
}
function fetchJson(key,method,url,headers,body){
 var b=rawFetch(key,method,url,headers,body),o=null;
 try{o=JSON.parse(b);}catch(e){}
 if(o===null){markFail(key,false);throw new Error(key+"返回无效");}
 return o;
}
function fmtSize(bytes){var n=numOf(bytes);if(n<=0)return "";
 var u=["B","KB","MB","GB","TB"],i=0;while(n>=1024&&i<4){n/=1024;i++;}
 return (i>=3?n.toFixed(2):Math.round(n))+u[i];}
// 画质只认标题实际写的档位，解析不到返回 0/「磁力」，不标假
function qualityOf(title){var t=textOf(title);
 if(/2160p|\b2160\b|4k|uhd/i.test(t))return {q:2160,label:"2160p",w:3840};
 if(/1080p|\b1080\b/i.test(t))return {q:1080,label:"1080p",w:1920};
 if(/720p|\b720\b/i.test(t))return {q:720,label:"720p",w:1280};
 if(/480p|\b480\b/i.test(t))return {q:480,label:"480p",w:854};
 return {q:0,label:"磁力",w:0};}
function isRemux(t){return /\b(bd)?remux\b/i.test(textOf(t));}
function isUnplayableDisc(t){return /\b(iso|bdmv)\b|\.iso\b/i.test(textOf(t))&&!isRemux(t);}
function remuxLabel(t){var q=qualityOf(t);return (q.q?q.label+" ":"")+"Remux";}
// 规格解析：只认发布标题里实际写的，解析不到不标（不标假杜比/HDR/帧率）
function specsOf(title){
 var t=" "+textOf(title).replace(/(\d)\.(\d)/g,"$1\u0001$2").replace(/[._-]+/g," ").replace(/\u0001/g,".")+" ",tags=[],sp={};
 var q=qualityOf(title);sp.quality=q.q;sp.qualityLabel=q.label;
 if(isRemux(title)){sp.remux=true;tags.push("原盘Remux");}
 if(q.q)tags.push(q.label);
 if(/\b(uhd\s*)?blu\s*ray\b|\bbd(rip|remux)?\b/i.test(t)&&!sp.remux)tags.push("蓝光");
 else if(/web\s*dl/i.test(t))tags.push("WEB-DL");
 else if(/webrip/i.test(t))tags.push("WEBRip");
 else if(/hdtv/i.test(t))tags.push("HDTV");
 if(/dolby\s*vision|\bdovi\b|\bdv\b/i.test(t)){sp.dolbyVision=true;tags.push("杜比视界");}
 if(/hdr10\s*\+|hdr10plus/i.test(t)){sp.hdr="HDR10+";tags.push("HDR10+");}
 else if(/hdr10/i.test(t)){sp.hdr="HDR10";tags.push("HDR10");}
 else if(/\bhdr\b/i.test(t)){sp.hdr="HDR";tags.push("HDR");}
 if(/\bhlg\b/i.test(t))tags.push("HLG");
 if(/atmos/i.test(t)){sp.atmos=true;tags.push("杜比全景声");}
 if(/truehd/i.test(t)){sp.audio="TrueHD";tags.push("TrueHD");}
 else if(/dts\s*:\s*x|dts\s*x/i.test(t)){sp.audio="DTS:X";tags.push("DTS:X");}
 else if(/dts\s*hd/i.test(t)){sp.audio="DTS-HD";tags.push("DTS-HD");}
 else if(/\bdts\b/i.test(t)){sp.audio="DTS";tags.push("DTS");}
 else if(/ddp|eac3|e\s*ac\s*3|dd\+|dolby\s*digital\s*plus/i.test(t)){sp.audio="DD+";tags.push("DD+");}
 else if(/\bdd\s*[257](\.1)?\b|\bac3\b|dolby\s*digital/i.test(t)){sp.audio="DD";tags.push("DD");}
 else if(/\bflac\b/i.test(t)){sp.audio="FLAC";tags.push("FLAC");}
 else if(/\baac\b/i.test(t)){sp.audio="AAC";tags.push("AAC");}
 else if(/\bopus\b/i.test(t)){sp.audio="Opus";tags.push("Opus");}
 var ch=/\b(7\.1|5\.1|2\.0)\b/.exec(t);
 if(ch&&(sp.audio||sp.atmos)){sp.channels=ch[1];tags.push(ch[1]+"声道");}
 if(/\bav1\b/i.test(t)){sp.codec="AV1";tags.push("AV1");}
 else if(/x265|h\s*265|hevc/i.test(t)){sp.codec="HEVC";tags.push("HEVC");}
 else if(/x264|h\s*264|\bavc\b/i.test(t)){sp.codec="AVC";tags.push("AVC");}
 if(/10\s*bit/i.test(t)){sp.bitDepth=10;tags.push("10bit");}
 var fps=/\b(23\.976|24|25|29\.97|30|48|50|59\.94|60|120)\s*fps\b/i.exec(t);
 if(fps){sp.fps=fps[1];tags.push(fps[1]+"fps");}
 if(/中字|简繁|简中|繁中|简体|繁体|中英字幕|双字|内封|外挂字幕|chs|cht|chinese\s*sub/i.test(t)){sp.subtitles="中字";tags.push("中字");}
 else if(/multisubs?|multi\s*subs?/i.test(t)){sp.subtitles="多语字幕";tags.push("多语字幕");}
 else if(/英字|english\s*sub/i.test(t)){sp.subtitles="英字";tags.push("英字");}
 else if(/字幕|subbed|\bsubs?\b/i.test(t)){sp.subtitles="带字幕";tags.push("带字幕");}
 if(/国语|普通话|中配|台配/.test(t))tags.push("国语");
 if(/粤语|港配/.test(t))tags.push("粤语");
 if(/日语|日配/.test(t))tags.push("日语");
 if(/韩语/.test(t))tags.push("韩语");
 if(/英语音轨|英文音轨/.test(t))tags.push("英语");
 if(/dual\s*audio|双音轨/i.test(t))tags.push("双音轨");
 else if(/multi\s*audio|多音轨/i.test(t))tags.push("多音轨");
 else if(/原声音轨/.test(t))tags.push("原声音轨");
 if(/双语/.test(t))tags.push("双语");
 if(/\bimax\b/i.test(t))tags.push("IMAX");
 if(/director'?s\s*cut|导演剪辑/i.test(t))tags.push("导演剪辑版");
 else if(/extended|加长版/i.test(t))tags.push("加长版");
 if(/\buncut\b|未删减/i.test(t))tags.push("未删减");
 var yr=/\b(19|20)\d{2}\b/.exec(t);sp.year=yr?yr[0]:"";
 sp.tags=tags;return sp;
}
function specLine(sp,size,seed,limit){
 var rest=sp.tags.filter(function(x){return x!=="原盘Remux"&&x!==sp.qualityLabel;});
 var first=sp.remux?(sp.quality?sp.qualityLabel+" Remux":"Remux"):(sp.quality?sp.qualityLabel:"");
 var head=(first?[first].concat(rest):rest).slice(0,limit||7).join(" · ");
 var tail=[];if(size)tail.push(size);if(seed>0)tail.push("做种 "+seed);
 return head+(tail.length?(head?" · ":"")+tail.join(" · "):"");
}
// 标题清洗：[发布组] 片名 S01E01 1080p WEBRip x265-GRP -> 片名 S01E01
function cleanTitle(raw){
 var t=textOf(raw).replace(/^\s*\[[^\]]*\]\s*/g,"").replace(/^\s*\[[^\]]*\]\s*/g,"");
 t=t.replace(/[._]+/g," ").replace(/\s+/g," ");
 var cut=t.search(/\b(2160p|1080p|720p|480p|4k|uhd|webrip|web dl|web|bluray|remux|bdremux|bdrip|brrip|hdtv|dvdrip|x264|x265|h264|h265|hevc|avc|aac|ac3|ddp?\d|atmos|amzn|nf|hmax|dsnp|proper|repack|internal|limited|10bit|hdr10|hdr|dovi|dv|dolby|atmos|truehd|dts|eac3|ddp|av1|imax|multi|dubbed|subbed|multisubs)\b/i);
 if(cut>2)t=t.substring(0,cut);
 t=t.replace(/\s*-\s*[A-Za-z0-9]+$/,"").replace(/[\s\-–—:：]+$/,"").replace(/^\s+|\s+$/g,"");
 return t.length>=2?t:textOf(raw);
}
function hashOf(magnet){var m=/btih:([a-zA-Z0-9]+)/.exec(textOf(magnet));return m?m[1].toUpperCase():"";}
function trackersOf(magnet){var out=[],re=/[?&]tr=([^&]+)/g,m;
 while((m=re.exec(textOf(magnet)))){var v=m[1];try{v=decodeURIComponent(v);}catch(e){}out.push(v);}return out;}
function isPublicTracker(u){var n=textOf(u).toLowerCase().replace(/\/+$/,""),i;
 for(i=0;i<TRACKERS.length;i++)if(TRACKERS[i].toLowerCase()===n)return true;return false;}
// 原磁力带非公共tracker=私有/自有tracker种子：只保留原tracker，绝不加公共tracker泄露hash
function magnetInfo(url){var tr=trackersOf(url),priv=false,i;
 for(i=0;i<tr.length;i++)if(!isPublicTracker(tr[i]))priv=true;
 return {hash:hashOf(url),trackers:tr,private:priv};}
function magnetOf(hash,title,trackers,isPrivate){
 var u="magnet:?xt=urn:btih:"+hash+"&dn="+enc(title),i;
 var list=isPrivate?(trackers||[]).filter(function(x){return !isPublicTracker(x);}):TRACKERS;
 for(i=0;i<list.length;i++)u+="&tr="+enc(list[i]);return u;}
function sanitizeMagnet(url){var mi=magnetInfo(url);if(!mi.private)return url;
 return magnetOf(mi.hash,"",mi.trackers.filter(function(x){return !isPublicTracker(x);}),true)
  .replace("&dn=","");}
var BIG_WARN_BYTES=10737418240,HUGE_BYTES=64424509440; // 10GiB警告 / 60GiB不自动选
function trafficWarning(sizeBytes){var n=numOf(sizeBytes);if(n<HUGE_BYTES&&n<BIG_WARN_BYTES)return "";
 if(n>=HUGE_BYTES)return "大体积"+fmtSize(n)+"，播放消耗大量流量且不自动选择，建议Wi-Fi下手动播放";
 return "大体积"+fmtSize(n)+"，播放将消耗大量流量，建议Wi-Fi下播放";}
// 统一条目：{provider,title,hash,size,seeders,cover,year,desc,adult}
function dramaOf(it){
 if(!it||!it.hash||!it.title)return null;
 if(!it.adult&&(isAdult(it.title)||isAdult(it.category)))return null; // 默认搜索成人一律过滤不标非成人
 if(isUnplayableDisc(it.title))return null; // ISO/BDMV不能直播不放可播
 var p=providerOf(it.provider),pname=p?p.name:it.provider;
 var sp=specsOf(it.title);
 var year=textOf(it.year)||sp.year;
 var sid=[it.provider,it.hash,enc(it.title),String(numOf(it.size)),String(numOf(it.seeders)),
  enc(it.cover||""),enc(year),it.adult?"1":"0",isRemux(it.title)?"1":"0",
  enc(it.score||""),enc(it.backdrop||""),enc(textOf(it.desc||"").substring(0,300)),
  enc((it.genres||[]).join("/")),enc(it.runtime||""),enc(it.language||""),
  it.private?"1":"0",enc(it.private?(it.trackers||[]).join("\n"):"")].join("|");
 var size=fmtSize(it.size),seed=numOf(it.seeders);
 var remark=specLine(sp,size,seed)+" · "+pname;
 var clean=cleanTitle(it.title);
 var meta=[];if(it.genres&&it.genres.length)meta.push(it.genres.join("/"));
 if(it.runtime)meta.push(it.runtime+"分钟");if(it.language)meta.push(it.language);
 var warn=trafficWarning(it.size);
 var desc="【规格】"+specLine(sp,size,seed,14)+(meta.length?"\n【信息】"+meta.join(" · "):"")+
  (warn?"\n【流量】"+warn:"")+
  (textOf(it.desc)?"\n"+textOf(it.desc):"")+
  (clean!==it.title?"\n原始标题："+it.title:"");
 return {id:host.dramaId(sid),source:host.source,sourceId:sid,
  title:clean,name:clean,desc:desc,intro:desc,
  cover:textOf(it.cover),coverUrl:textOf(it.cover),backdrop:textOf(it.backdrop||it.cover),backdropUrl:textOf(it.backdrop||it.cover),logo:"",
  channelName:pname,categoryName:it.adult?"成人":pname,remark:remark,
  totalEpisode:1,episodeCount:1,adult:!!it.adult,
  tags:sp.tags.concat(numOf(it.size)>=HUGE_BYTES?["大体积"]:[]).concat(it.genres||[]).slice(0,14),
  remux:isRemux(it.title),actors:[],actor:"",
  score:numOf(it.score)>0?String(numOf(it.score)):"",rating:numOf(it.score)>0?String(numOf(it.score)):"",
  views:"",heat:seed>0?String(seed):"",
  onlineDate:year,releaseStatus:remark,dyKind:/S\d{1,2}E\d{1,3}/i.test(it.title)?"series":"movie",lineName:pname,
  seeders:seed,sizeBytes:numOf(it.size),sizeText:size,fileSize:size,specs:sp,
  warning:warn,trafficWarning:warn,private:!!it.private,
  autoSelect:!isRemux(it.title)&&numOf(it.size)<HUGE_BYTES};
}
function dramasOf(list){var out=[],i;for(i=0;i<list.length;i++){var d=dramaOf(list[i]);if(d)out.push(d);}return out;}
// 无海报补图：按清洗片名查维基 pageimage，串行、缓存7天（含查不到），
// 页标题与片名词重合过半才贴，贴错不如灰；成人条目不补
var COVER_STOP={the:1,a:1,an:1,of:1,and:1,or:1,season:1,episode:1,part:1,vol:1,series:1};
function coverWords(q){var w=textOf(q).toLowerCase().split(/[^a-z0-9\u4e00-\u9fff]+/),out=[],i;
 for(i=0;i<w.length;i++)if(w[i].length>1&&!COVER_STOP[w[i]])out.push(w[i]);return out;}
// 错图门槛：去停用词后短标题(<=2词)须全词命中，长标题>=75%且首词命中，贴错不如灰
function coverTitleMatch(q,cand){
 var need=coverWords(q);if(!need.length)return false;
 var cw=coverWords(cand),set={},i;for(i=0;i<cw.length;i++)set[cw[i]]=1;
 var ct=textOf(cand).toLowerCase(),hit=0;
 for(i=0;i<need.length;i++)if(set[need[i]]||(/[\u4e00-\u9fff]/.test(need[i])&&ct.indexOf(need[i])>=0))hit++;
 if(need.length<=2)return hit===need.length;
 return hit>=Math.ceil(need.length*0.75)&&(set[need[0]]||ct.indexOf(need[0])>=0);
}
function wikiCover(title,forceTv){
 var q=textOf(title).replace(/\bS\d{1,2}E\d{1,3}\b/i,"").replace(/\b(19|20)\d{2}\b/,"")
  .replace(/\s+/g," ").replace(/^\s+|\s+$/g,"");
 if(q.length<2)return "";
 var ck="magnetagg-cover2:"+q,hit=cacheGet(ck); // v2键废弃旧版失败毒化缓存
 if(hit&&hit.at&&Date.now()-hit.at<(hit.url?604800000:43200000))return hit.url||"";
 var lang=/[\u4e00-\u9fff]/.test(q)?"zh":"en",url="",hadError=false;
 if(forceTv||/\bS\d{1,2}E\d{1,3}\b/i.test(textOf(title))){
  try{var tv=fetchJson("tvmaze","GET","https://api.tvmaze.com/singlesearch/shows?q="+enc(q),
   {"User-Agent":UA,"Accept":"application/json"},null);
   if(isRecord(tv)&&isRecord(tv.image)&&(tv.image.medium||tv.image.original)&&coverTitleMatch(q,tv.name))
    url=textOf(tv.image.original||tv.image.medium);
  }catch(e){hadError=true;}
 }
 if(!url&&budgetLeft()>6000&&!circuitOpen("wiki")){
  try{
   var d=fetchJson("wiki","GET","https://"+lang+".wikipedia.org/w/api.php?action=query"+
    "&generator=search&gsrsearch="+enc(q)+"&gsrlimit=3&prop=pageimages&piprop=thumbnail"+
    "&pithumbsize=400&format=json",{"User-Agent":UA,"Accept":"application/json"},null);
   var pages=isRecord(d.query)&&isRecord(d.query.pages)?d.query.pages:{},k;
   for(k in pages){var pg=pages[k];
    if(!isRecord(pg)||!isRecord(pg.thumbnail)||!pg.thumbnail.source)continue;
    if(coverTitleMatch(q,pg.title)){url=textOf(pg.thumbnail.source);break;}}
  }catch(e){hadError=true;}
 }
 // 成功缓存7天；确认无结果缓存12小时；网络/预算/熔断出错不缓存，下次重试不毒化
 if(url)cacheSet(ck,{at:Date.now(),url:url},1209600000);
 else if(!hadError)cacheSet(ck,{at:Date.now(),url:""},86400000);
 return url;
}
function supplementCovers(items,limit,forceTv){
 var done=0,i;
 for(i=0;i<items.length&&done<limit;i++){
  if(budgetLeft()<3500)break; // 单请求封顶在预算内，留足返回余量即可
  if(items[i].cover||items[i].adult)continue;
  done++;
  var u=wikiCover(items[i].title,forceTv);
  if(u){items[i].cover=u;items[i].coverUrl=u;
   if(!items[i].backdrop){items[i].backdrop=u;items[i].backdropUrl=u;}
   // 封面回写sid，否则进详情parseSid拿到空封面（海报进详情丢）
   var pp=textOf(items[i].sourceId).split("|");while(pp.length<17)pp.push("");
   pp[5]=enc(u);if(!pp[10])pp[10]=enc(u);
   items[i].sourceId=pp.join("|");items[i].id=host.dramaId(items[i].sourceId);}
 }
 return items;
}
function decodeEntities(s){return textOf(s).replace(/&amp;/g,"&").replace(/&lt;/g,"<")
 .replace(/&gt;/g,">").replace(/&quot;/g,'"').replace(/&#0?39;/g,"'").replace(/<!\[CDATA\[|\]\]>/g,"");}
function xmlTag(block,tag){var m=new RegExp("<"+tag+"[^>]*>([\\s\\S]*?)</"+tag+">").exec(block);
 return m?decodeEntities(m[1].replace(/^\s+|\s+$/g,"")):"";}
// ---- 各来源搜索（串行调用，失败跳过该源）----
function searchPansou(q){
 var base=baseOf("pansouBase","magnetagg-pansou-base");
 if(!base)return []; // 没配自建 PanSou 地址跳过，不报错
 var d=fetchJson("pansou","GET",base+"/api/search?kw="+enc(q)+"&res=merge&cloud_types=magnet",
  {"User-Agent":UA,"Accept":"application/json"},null);
 var data=isRecord(d.data)?d.data:d;
 var merged=isRecord(data.merged_by_type)?data.merged_by_type:{};
 var list=Array.isArray(merged.magnet)?merged.magnet:[],out=[],i;
 for(i=0;i<list.length;i++){var it=list[i],url=textOf(it.url||it.link),hash=hashOf(url);
  if(hash){var mi=magnetInfo(url);out.push({provider:"pansou",title:textOf(it.note||it.title||q),
   hash:hash,size:0,seeders:0,trackers:mi.trackers,private:mi.private});}}
 return out;
}
function searchJianpian(q){
 var base=baseOf("jianpianBase","magnetagg-jianpian-base");
 if(!base)return []; // 没配荐片地址跳过，不报错
 var d=fetchJson("jianpian","GET",base+"/api/video/search?key="+enc(q)+"&page=1",
  {"User-Agent":"jianpian-android/350","Accept":"application/json"},null);
 var list=Array.isArray(d.data)?d.data:[],out=[],i;
 for(i=0;i<list.length;i++){var it=list[i];
  // 荐片搜索只给剧目，磁力在详情 new_ftp_list，详情时再取；此处以剧目 id 占位 hash 字段
  if(it.id)out.push({provider:"jianpian",title:textOf(it.title||it.name),hash:"JP"+textOf(it.id),
   size:0,seeders:0,cover:textOf(it.thumbnail||it.cover),desc:textOf(it.mask||"")});}
 return out;
}
function jianpianDetail(id){
 var base=baseOf("jianpianBase","magnetagg-jianpian-base");
 if(!base)throw new Error("荐片未配置地址");
 var d=fetchJson("jianpian","GET",base+"/api/node/detail?channel=wandoujia&token=&id="+enc(id),
  {"User-Agent":"jianpian-android/350","Accept":"application/json"},null);
 var data=isRecord(d.data)?d.data:{},ftp=Array.isArray(data.new_ftp_list)?data.new_ftp_list:[],out=[],i;
 for(i=0;i<ftp.length;i++){var url=textOf(ftp[i].url),hash=hashOf(url);
  out.push({title:textOf(ftp[i].title||("第"+(i+1)+"集")),
   url:hash?(trackersOf(url).length?sanitizeMagnet(url):magnetOf(hash,ftp[i].title)):url});}
 return out;
}
function searchKnaben(q,adultOnly){
 var body=JSON.stringify({search_type:"100%",search_field:"title",query:q,
  order_by:"seeders",order_direction:"desc",hide_unsafe:true,hide_xxx:!adultOnly,size:50});
 var d=fetchJson("knaben","POST","https://api.knaben.org/v1",
  {"User-Agent":UA,"Content-Type":"application/json","Accept":"application/json"},body);
 var hits=Array.isArray(d.hits)?d.hits:[],out=[],i;
 for(i=0;i<hits.length;i++){var h=hits[i],adult=isAdult(h.category);
  if(!h.hash)continue;
  if(adultOnly?!adult:adult)continue;
  var kmi=magnetInfo(h.magnetLink||h.magnet||"");
  out.push({provider:"knaben",title:textOf(h.title),hash:textOf(h.hash).toUpperCase(),
   size:numOf(h.bytes),seeders:numOf(h.seeders||h.liveSeeders),adult:!!adultOnly,
   category:textOf(h.category),trackers:kmi.trackers,private:kmi.private});}
 return out;
}
function apibayItems(list,adultOnly){var out=[],i;list=Array.isArray(list)?list:[];
 for(i=0;i<list.length;i++){var it=list[i],cat=textOf(it.category);
  if(!it.info_hash||it.info_hash==="0000000000000000000000000000000000000000")continue;
  if(adultOnly?(cat.charAt(0)!=="5"):(cat.charAt(0)==="5"))continue; // 5xx=成人，默认过滤
  out.push({provider:"apibay",title:textOf(it.name),hash:textOf(it.info_hash).toUpperCase(),
   size:numOf(it.size),seeders:numOf(it.seeders),adult:!!adultOnly});}
 return out;}
function searchApibay(q){
 var d=fetchJson("apibay","GET","https://apibay.org/q.php?q="+enc(q)+"&cat=200",
  {"User-Agent":UA,"Accept":"application/json"},null);
 return apibayItems(d,false);
}
function nyaaItems(xml){var out=[],blocks=textOf(xml).split("<item>"),i;
 for(i=1;i<blocks.length;i++){var b=blocks[i],hash=xmlTag(b,"nyaa:infoHash");
  if(!hash)continue;
  var sizeText=xmlTag(b,"nyaa:size"),m=/([\d.]+)\s*(GiB|MiB|KiB|GB|MB)/i.exec(sizeText),size=0;
  if(m){var mult=/g/i.test(m[2])?1073741824:(/m/i.test(m[2])?1048576:1024);size=parseFloat(m[1])*mult;}
  out.push({provider:"nyaa",title:xmlTag(b,"title"),hash:hash.toUpperCase(),size:size,
   seeders:numOf(xmlTag(b,"nyaa:seeders")),category:xmlTag(b,"nyaa:category")});}
 return out;}
function searchNyaa(q){
 var xml=rawFetch("nyaa","GET","https://nyaa.si/?page=rss&q="+enc(q)+"&c=1_0&f=0",
  {"User-Agent":UA},null);
 return nyaaItems(xml);
}
function searchJackett(q){
 var base=baseOf("jackettBase","magnetagg-jackett-base");
 if(!base)return []; // 没配自建 Jackett 地址跳过，不报错
 var cfg=config();
 var url=base+"/api/v2.0/indexers/all/results/torznab/api?t=search&cat=2000,5000&q="+enc(q)+
  (cfg.jackettKey?"&apikey="+enc(cfg.jackettKey):"");
 var xml=rawFetch("jackett","GET",url,{"User-Agent":UA},null);
 var out=[],blocks=textOf(xml).split("<item>"),i;
 for(i=1;i<blocks.length;i++){var b=blocks[i];
  var mm=/magnet:\?[^"<\s]+/.exec(b),hash=mm?hashOf(decodeEntities(mm[0])):"";
  if(!hash){var ih=/name="infohash"\s+value="([a-zA-Z0-9]+)"/.exec(b);if(ih)hash=ih[1].toUpperCase();}
  if(!hash)continue;
  var seed=/name="seeders"\s+value="(\d+)"/.exec(b);
  var cats=b.match(/name="category"\s+value="6\d{3}"/)?"XXX":"";
  var jmi=mm?magnetInfo(decodeEntities(mm[0])):{trackers:[],private:false};
  out.push({provider:"jackett",title:xmlTag(b,"title"),hash:hash,category:cats,
   size:numOf(xmlTag(b,"size")),seeders:seed?numOf(seed[1]):0,
   trackers:jmi.trackers,private:jmi.private});}
 return out;
}
function ytsItems(d){var movies=isRecord(d.data)&&Array.isArray(d.data.movies)?d.data.movies:[],out=[],i,j;
 for(i=0;i<movies.length;i++){var mv=movies[i],tors=Array.isArray(mv.torrents)?mv.torrents:[];
  for(j=0;j<tors.length;j++){var t=tors[j];
   if(t.hash)out.push({provider:"yts",title:textOf(mv.title_long||mv.title)+" "+textOf(t.quality),
    hash:textOf(t.hash).toUpperCase(),size:numOf(t.size_bytes),seeders:numOf(t.seeds),
    cover:textOf(mv.large_cover_image||mv.medium_cover_image),year:textOf(mv.year),
    backdrop:textOf(mv.background_image_original||mv.background_image||""),
    score:numOf(mv.rating),genres:Array.isArray(mv.genres)?mv.genres:[],
    runtime:numOf(mv.runtime),language:textOf(mv.language||""),
    desc:textOf(mv.summary_full||mv.summary||"")});}}
 return out;}
function ytsFetch(query){
 // 镜像串行容错：新主域 movies-api.accel.li 优先，旧域名 301 跟随，403/429 熔断即停
 var lastErr=null,i,t0=Date.now();
 for(i=0;i<YTS_HOSTS.length;i++){
  if(i>0&&(Date.now()-t0>12000||budgetLeft()<20000))break; // 单源子预算12秒/留20秒给后续源
  try{return fetchJson("yts","GET",YTS_HOSTS[i]+"/api/v2/list_movies.json?"+query,
   {"User-Agent":UA,"Accept":"application/json"},null);}
  catch(e){lastErr=e;if(circuitOpen("yts")||budgetLeft()<9000)break;}}
 throw lastErr||new Error("YTS无响应");
}
function searchYts(q){
 return ytsItems(ytsFetch("limit=20&sort_by=seeds&query_term="+enc(q)));
}

function sizeParse(t){var m=/([\d.,]+)\s*(TB|GB|MB|KB|GiB|MiB|KiB)/i.exec(textOf(t));if(!m)return 0;
 var n=parseFloat(m[1].replace(/,/g,"")),u=m[2].toLowerCase();
 return n*(u[0]==="t"?1099511627776:u[0]==="g"?1073741824:u[0]==="m"?1048576:1024);}
function rssItems(key,xml){var out=[],blocks=textOf(xml).split("<item>"),i;
 for(i=1;i<blocks.length;i++){var b=blocks[i];
  var mm=/magnet:\?[^"<\s]+/.exec(decodeEntities(b)),hash=mm?hashOf(mm[0]):"";
  if(!hash){var ih=/name="infohash"\s+value="([a-zA-Z0-9]+)"/.exec(b);if(ih)hash=ih[1].toUpperCase();}
  if(!hash)continue;
  var seed=/name="seeders"\s+value="(\d+)"/.exec(b);
  var sz=numOf(xmlTag(b,"size"))||sizeParse(xmlTag(b,"description"));
  var rmi=mm?magnetInfo(mm[0]):{trackers:[],private:false};
  var rcat=(b.match(/name="category"\s+value="6\d{3}"/)?"XXX ":"")+xmlTag(b,"category");
  out.push({provider:key,title:xmlTag(b,"title"),hash:hash,size:sz,category:rcat,
   seeders:seed?numOf(seed[1]):0,trackers:rmi.trackers,private:rmi.private});}
 return out;}
function searchBitsearch(q){
 var hosts=["https://bitsearch.eu","https://solidtorrents.eu","https://bitsearch.to"],last=null,i,t0=Date.now();
 for(i=0;i<hosts.length;i++){if(i>0&&(Date.now()-t0>10000||budgetLeft()<15000))break;try{
  var d=fetchJson("bitsearch","GET",hosts[i]+"/api/v1/search?q="+enc(q)+"&limit=50&sort=seeders&order=desc",
   {"User-Agent":UA,"Accept":"application/json"},null);
  var list=Array.isArray(d)?d:(d.results||d.data||d.torrents||[]),out=[],j;
  for(j=0;j<list.length;j++){var it=list[j],hash=textOf(it.infoHash||it.info_hash||it.hash||hashOf(it.magnet||""));
   if(hash&&!isAdult(it.category)){var bmi=magnetInfo(it.magnet||"");
    out.push({provider:"bitsearch",title:textOf(it.title||it.name),category:textOf(it.category),
     hash:hash.toUpperCase(),size:numOf(it.size||it.size_bytes||it.bytes),seeders:numOf(it.seeders||it.seeds),
     trackers:bmi.trackers,private:!!(it.private||bmi.private)});}}
  return out;}catch(e){last=e;if(circuitOpen("bitsearch"))break;}}
 throw last||new Error("BitSearch无响应");}
function searchBt4g(q){
 return rssItems("bt4g",rawFetch("bt4g","GET",
  "https://bt4gprx.com/search?q="+enc(q)+"&orderby=seeders&category=movie&p=1&page=rss",
  {"User-Agent":UA},null));}
function searchDmhy(q){
 return rssItems("dmhy",rawFetch("dmhy","GET",
  "https://share.dmhy.org/topics/rss/rss.xml?keyword="+enc(q),{"User-Agent":UA},null)).slice(0,60);}
function searchTosho(q){
 return rssItems("tosho",rawFetch("tosho","GET",
  "https://feed.animetosho.xyz/api?t=search&cat=5070&extended=1&limit=50&q="+enc(q),
  {"User-Agent":UA},null));}
var SEARCHERS={pansou:searchPansou,jianpian:searchJianpian,knaben:searchKnaben,
 apibay:searchApibay,nyaa:searchNyaa,jackett:searchJackett,yts:searchYts,
 bitsearch:searchBitsearch,bt4g:searchBt4g,dmhy:searchDmhy,tosho:searchTosho};
var BIG=[{id:"all",name:"全部"},{id:"movie",name:"电影"},{id:"series",name:"剧集"},
 {id:"anime",name:"动漫"},{id:"remux",name:"原盘Remux"}];
function categories(){
 var list=[],i;
 for(i=0;i<BIG.length;i++)list.push({id:BIG[i].id,name:BIG[i].name,kind:"channel",
  group:"磁力聚合",recommendable:true,recommendId:BIG[i].id,source:"official",adult:false});
 // 成人分类只给标记 adult:true 供宿主门控，宿主成人解锁后才展示，模块不默认露
 list.push({id:"adult",name:"成人",kind:"channel",group:"磁力聚合",recommendable:false,
  recommendId:"adult",source:"official",adult:true});
 list.items=list;list.incomplete=false;return list;
}
function catKeyOf(c){var id=isRecord(c)?textOf(c.id||c.recommendId):textOf(c);
 if(!id||id==="all"||id==="全部"||id==="recommend")return "all";
 if(id==="adult"||id==="成人")return "adult";
 if(id==="movie"||id==="电影")return "movie";
 if(id==="series"||id==="剧集"||id==="电视剧")return "series";
 if(id==="anime"||id==="动漫")return "anime";
 if(id==="remux"||id==="原盘"||id==="原盘Remux")return "remux";
 if(id.indexOf("p:")===0)return id.substring(2); // 旧版按来源分类兼容
 return providerOf(id)?id:"all";}
function validCategory(c){return !!catKeyOf(c);}
function apibayTop(cat){
 return apibayItems(fetchJson("apibay","GET",
  "https://apibay.org/precompiled/data_top100_"+cat+".json",
  {"User-Agent":UA,"Accept":"application/json"},null),false);
}
function tryOr(fn,fb){try{return fn();}catch(e){return fb;}}
function latestOf(key,page){
 if(key==="adult"){
  try{return apibayItems(fetchJson("apibay","GET",
   "https://apibay.org/precompiled/data_top100_500.json",
   {"User-Agent":UA,"Accept":"application/json"},null),true);}
  catch(e){return searchKnaben("1080p",true);}
 }
 if(key==="movie")return [].concat(
   tryOr(function(){return ytsItems(ytsFetch("limit=20&page="+page+"&sort_by=download_count"));},[]),
   tryOr(function(){return apibayTop("207");},[]));
 if(key==="series")return [].concat(
   tryOr(function(){return apibayTop("208");},[]),
   tryOr(function(){return searchKnaben("1080p",false).filter(function(it){
     return /S\d{1,2}E\d{1,3}/i.test(it.title);});},[]));
 if(key==="anime")return nyaaItems(rawFetch("nyaa","GET",
  "https://nyaa.si/?page=rss&c=1_2&f=0",{"User-Agent":UA},null));
 
 if(key==="remux"){var qs=["Remux"],src=["knaben","apibay","bitsearch","bt4g","nyaa"],all=[],qi,si;
  for(qi=0;qi<qs.length;qi++)for(si=0;si<src.length;si++){
   if(all.length>=30||(si>0&&budgetLeft()<18000))break; // 预留补图预算，Remux分类不再无海报
   try{all=all.concat(SEARCHERS[src[si]](qs[qi]));}catch(e){}}
  return all.filter(function(it){return isRemux(it.title)&&!isUnplayableDisc(it.title);});}
 if(key==="apibay")return apibayTop("207");
 if(key==="nyaa")return latestOf("anime",page);
 if(key==="yts")return ytsItems(ytsFetch("limit=20&page="+page+"&sort_by=download_count"));
 if(key==="knaben")return searchKnaben("1080p",false);
 if(key==="all")return [].concat(
   tryOr(function(){return ytsItems(ytsFetch("limit=20&page="+page+"&sort_by=download_count"));},[]),
   tryOr(function(){return apibayTop("207");},[]),
   tryOr(function(){return latestOf("anime",page);},[]));
 return latestOf("all",page);
}
function catalogPage(page,category){
 DEADLINE=Date.now()+17000; // #833宿主catalogPage20秒报废，预算须<20秒
 try{return catalogPageInner(page,category);}finally{DEADLINE=0;} // 预算不泄漏到下个入口
}
function catalogPageInner(page,category){
 page=Math.max(1,Math.floor(numOf(page))||1);
 var key=catKeyOf(category),cacheKey="magnetagg-cat2:"+key+":"+page,hit=cacheGet(cacheKey);
 if(hit&&hit.at&&Date.now()-hit.at<1080000)return hit.data; // 列表缓存18分
 var keys=key==="all"?["yts","apibay","nyaa","knaben"]:[key];
 var items=[],seen={},lastErr=null,i,j;
 for(i=0;i<keys.length;i++){
  if(items.length>=40||(items.length>=12&&budgetLeft()<8000)||(items.length>=1&&budgetLeft()<5000))break;
  try{var got=dramasOf(latestOf(keys[i],page));
   for(j=0;j<got.length;j++){var dk=got[j].sourceId.split("|")[1];
    if(!seen[dk]){seen[dk]=true;items.push(got[j]);}}
  }catch(e){lastErr=e;}
 }
 if(!items.length)throw lastErr||new Error("磁力聚合暂无内容，请用搜索");
 items.sort(function(a,b){var ca=a.cover?1:0,cb=b.cover?1:0;
  return cb-ca||b.seeders-a.seeders;});
 var dedup=[],seenT={},di;
 for(di=0;di<items.length;di++){var tk=items[di].title.toLowerCase();
  if(seenT[tk])continue;seenT[tk]=true;dedup.push(items[di]);}
 items=(key==="remux"?items:dedup).slice(0,40);
 if(key!=="adult"&&budgetLeft()>6000)supplementCovers(items,5,key==="series"||key==="anime");
 var out={items:items,hasMore:key==="yts"||key==="movie",
  warning:items.some(function(x){return x.sizeBytes>=HUGE_BYTES;})?
   "含60GB以上大体积资源，播放消耗大量流量且不自动选择":""};
 cacheSet(cacheKey,{at:Date.now(),data:out},86400000);
 return out;
}
function recommendations(genre,cursor,seen){
 var offset=cursor&&numOf(cursor.offset)>0?Math.floor(numOf(cursor.offset)):0;
 var data=catalogPage(Math.floor(offset/20)+1,genre||"all");
 return {items:data.items,cursor:{genre:textOf(genre||"recommend"),offset:offset+20},hasMore:data.hasMore};
}
function validRecommendation(){return null;}
function rankingPage(boardId,page){
 var d=catalogPage(page||1,"all"),items=[],i;
 for(i=0;i<d.items.length;i++)items.push({rank:i+1,drama:d.items[i],metric:d.items[i].remark});
 return {items:items,hasMore:d.hasMore};
}
function search(page,query){
 DEADLINE=Date.now()+45000;
 try{return searchInner(page,query);}finally{DEADLINE=0;}
}
function searchInner(page,query){
 var q=textOf(query).replace(/^\s+|\s+$/g,""),onlyRemux=/原盘|remux/i.test(q);
 if(onlyRemux)q=(q.replace(/原盘|只看|remux/gi,"").replace(/\s+/g," ").replace(/^\s+|\s+$/g,"")+" Remux").replace(/^\s+|\s+$/g,"");
 if(!q)throw new Error("请输入搜索关键词");
 var cacheKey="magnetagg-search2:"+q,hit=cacheGet(cacheKey);
 if(hit&&hit.at&&Date.now()-hit.at<900000)return hit.data; // 搜索缓存15分
 // 串行逐源搜索（不并发刷站），未配置源直接跳过，infohash 去重，做种数排序
 var items=[],seen={},lastErr=null,i,j,tStart=Date.now();
 for(i=0;i<PROVIDERS.length;i++){
  // 稀疏搜索软截止：有结果26秒/无结果36秒停，不烧满45秒；留补图预算
  var elapsed=Date.now()-tStart;
  if(items.length>=40||elapsed>36000||(items.length>=1&&elapsed>26000)||
   (items.length>=8&&budgetLeft()<14000)||(items.length>=20&&budgetLeft()<20000))break;
  var key=PROVIDERS[i].key;
  try{var got=dramasOf(SEARCHERS[key](q));
   for(j=0;j<got.length;j++){var dk=got[j].sourceId.split("|")[1];
    if(!seen[dk]){seen[dk]=true;items.push(got[j]);}}
  }catch(e){lastErr=e;}
 }
 if(!items.length)throw lastErr||new Error("没有搜到磁力资源");
 if(onlyRemux)items=items.filter(function(x){return x.remux;});
 items.sort(function(a,b){return b.seeders-a.seeders;});
 items=items.slice(0,60);supplementCovers(items,8);
 var out={items:items,hasMore:false,
  warning:items.some(function(x){return x.sizeBytes>=HUGE_BYTES;})?
   "含60GB以上大体积资源，播放消耗大量流量且不自动选择":""};
 cacheSet(cacheKey,{at:Date.now(),data:out},86400000);
 return out;
}
function suggestions(query){
 // 轻量联想：只查缓存或单源(apibay→yts)7秒预算，不跑全量11源搜索
 var q=textOf(query).replace(/^\s+|\s+$/g,"");
 if(q.length<2)return [];
 var hit=cacheGet("magnetagg-search2:"+q),out=[],seen={},i;
 function pushTitles(list){for(var j=0;j<list.length&&out.length<10;j++){
  var t=list[j].title;if(t&&!seen[t]){seen[t]=true;out.push(t);}}}
 if(hit&&hit.at&&Date.now()-hit.at<900000&&hit.data){pushTitles(hit.data.items||[]);return out;}
 DEADLINE=Date.now()+7000;
 try{
  try{pushTitles(dramasOf(searchApibay(q)));}catch(e){}
  if(out.length<5&&budgetLeft()>2500){try{pushTitles(dramasOf(searchYts(q)));}catch(e2){}}
 }finally{DEADLINE=0;}
 return out;
}
function parseSid(sid){var p=textOf(sid).split("|");
 return {provider:p[0]||"",hash:p[1]||"",title:decodeURIComponent(p[2]||""),
  size:numOf(p[3]),seeders:numOf(p[4]),cover:decodeURIComponent(p[5]||""),
  year:decodeURIComponent(p[6]||""),adult:p[7]==="1",remux:p[8]==="1",
  score:decodeURIComponent(p[9]||""),backdrop:decodeURIComponent(p[10]||""),
  desc:decodeURIComponent(p[11]||""),genres:p[12]?decodeURIComponent(p[12]).split("/"):[],runtime:decodeURIComponent(p[13]||""),
  language:decodeURIComponent(p[14]||""),private:p[15]==="1",
  trackers:p[16]?decodeURIComponent(p[16]).split("\n"):[]};}
function detail(sourceId){
 DEADLINE=0; // 防search/catalog预算泄漏进详情
 try{return detailInner(sourceId);}finally{DEADLINE=0;}
}
function detailInner(sourceId){
 var sid=textOf(sourceId),it=parseSid(sid);
 if(!it.hash)throw new Error("磁力条目无效");
 var cacheKey="magnetagg-detail2:"+sid,hit=cacheGet(cacheKey);
 if(hit&&hit.at&&Date.now()-hit.at<900000)return hit.data; // 详情缓存15分
 var drama=dramaOf(it);
 if(!drama)throw new Error("磁力条目无效");
 if(!drama.cover&&!drama.adult){DEADLINE=Date.now()+20000;
  try{var cu=wikiCover(drama.title,drama.dyKind==="series");
   if(cu){drama.cover=cu;drama.coverUrl=cu;drama.backdrop=cu;drama.backdropUrl=cu;
    var pp=sid.split("|");while(pp.length<17)pp.push("");pp[5]=enc(cu);if(!pp[10])pp[10]=enc(cu);
    sid=pp.join("|");drama.sourceId=sid;drama.id=host.dramaId(sid);}}catch(e){}
  DEADLINE=0;}
 var chapters=[],i;
 if(it.provider==="jianpian"&&it.hash.indexOf("JP")===0){
  var eps=jianpianDetail(it.hash.substring(2));
  if(!eps.length)throw new Error("荐片暂无磁力线路");
  for(i=0;i<eps.length;i++)chapters.push(chapterOf(sid,drama,i,eps[i].title,eps[i].url));
 }else{
  chapters.push(chapterOf(sid,drama,0,drama.remark,
   magnetOf(it.hash,it.title,it.trackers,it.private)));
 }
 drama.totalEpisode=chapters.length;drama.episodeCount=chapters.length;
 for(i=0;i<chapters.length;i++)chapters[i].totalEpisodes=chapters.length;
 var out={drama:drama,chapters:chapters};
 cacheSet(cacheKey,{at:Date.now(),data:out},86400000);
 return out;
}
function chapterOf(sid,drama,idx,title,url){
 return {id:host.chapterId(sid,String(idx+1)),source:host.source,
  sourceId:sid+":"+(idx+1),dramaSourceId:sid,title:title,
  currentEpisode:idx+1,episodeIndex:idx+1,videoUrl:url,backupUrls:[],duration:0,
  cover:drama.cover,locked:false,isLocked:false,unlockRequired:false,playable:true,
  adult:!!drama.adult,sizeBytes:numOf(drama.sizeBytes),sizeText:drama.sizeText||"",
  warning:drama.warning||"",trafficWarning:drama.warning||"",
  autoSelect:drama.autoSelect!==false,remux:!!drama.remux,private:!!drama.private,
  specs:drama.specs,tags:drama.tags,score:drama.score||"",
  dramaTitle:drama.title,dramaCover:drama.cover,dramaDesc:drama.desc,lineName:drama.lineName};
}
function resolveMedia(task){
 DEADLINE=0;
 try{return resolveMediaInner(task);}finally{DEADLINE=0;}
}
function resolveMediaInner(task){
 task=task||{};var ch=isRecord(task.chapter)?task.chapter:{};
 var url=textOf(ch.videoUrl||task.videoUrl||"");
 if(!url&&ch.dramaSourceId){
  var det=detail(ch.dramaSourceId);
  var idx=Math.max(0,(numOf(ch.episodeIndex||ch.currentEpisode)||1)-1);
  if(det.chapters[idx]){url=det.chapters[idx].videoUrl;ch=det.chapters[idx];}
 }
 if(url.indexOf("magnet:")!==0)throw new Error("磁力链接无效");
 url=sanitizeMagnet(url); // private种子剥掉误加的公共tracker
 var sidIt=ch.dramaSourceId?parseSid(ch.dramaSourceId):null;
 var origTitle=sidIt&&sidIt.title?sidIt.title:textOf(ch.title);
 var sizeBytes=numOf(ch.sizeBytes)||(sidIt?numOf(sidIt.size):0);
 var adult=!!(ch.adult||(sidIt&&sidIt.adult)||isAdult(origTitle));
 var warn=trafficWarning(sizeBytes);
 var autoSel=!(isRemux(origTitle))&&sizeBytes<HUGE_BYTES; // Remux或>=60GB不自动选
 var cacheKey="magnetagg-media2:"+hashOf(url)+":"+sizeBytes+":"+(adult?1:0),hit=cacheGet(cacheKey);
 if(hit&&hit.at&&Date.now()-hit.at<1800000)return hit.data; // 取流缓存30分
 var quality=qualityOf(origTitle+" "+textOf(ch.dramaTitle)),remux=isRemux(origTitle);
 var rsp=specsOf(origTitle); // 用sid原标题解析规格，不用截断的章节规格行
 if(remux)quality={q:quality.q,label:remuxLabel(origTitle),w:quality.w};
 var lineName=textOf(ch.lineName)||"磁力聚合";
 var variant={url:url,referer:"",userAgent:UA,credentials:{userAgent:UA},
  headers:{"User-Agent":UA},quality:quality.q,width:quality.w,height:quality.q,
  definition:quality.q,resolution:quality.label,qualityLabel:quality.label,
  codec:rsp.codec||"",type:"magnet",lineName:lineName,siteId:"magnetagg",backupUrls:[],remux:remux,
  autoSelect:autoSel,defaultOptimal:autoSel,adult:adult,sizeBytes:sizeBytes,sizeText:fmtSize(sizeBytes),
  warning:warn,trafficWarning:warn,specs:rsp,tags:rsp.tags};
 var out={url:url,referer:"",userAgent:UA,credentials:variant.credentials,
  headers:variant.headers,quality:quality.q,width:quality.w,height:quality.q,
  definition:quality.q,resolution:quality.label,qualityLabel:quality.label,
  codec:rsp.codec||"",type:"magnet",variants:[variant],officialTiers:[variant],specs:rsp,tags:rsp.tags,
  qualityList:[variant],qualities:[variant],officialMax:quality.q,
  isOfficialMax:autoSel,autoSelect:autoSel,defaultOptimal:autoSel,remux:remux,adult:adult,
  sizeBytes:sizeBytes,sizeText:fmtSize(sizeBytes),warning:warn,trafficWarning:warn,
  qualitySource:"official",backupUrls:[]};
 cacheSet(cacheKey,{at:Date.now(),data:out},86400000);
 return out;
}
function warmup(){return {ok:true,deviceId:"",installId:""};}
function seasons(){return [];}
module.exports={categories:categories,validCategory:validCategory,catalogPage:catalogPage,
 search:search,suggestions:suggestions,rankingPage:rankingPage,detail:detail,
 resolveMedia:resolveMedia,recommendations:recommendations,
 validRecommendation:validRecommendation,seasons:seasons,warmup:warmup};
