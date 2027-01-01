// 磁力聚合源 v1.0.9（绿果模块）
// 1.0.9 重复资源合并+加载性能：同一部片/同一集多清晰度/编码/字幕变体
// (含YTS同片多torrent、apibay与YTS同片)列表只出一张卡，去重键=规范化
// 中文名/英文名+年份+季集(无年份条目只在同名同集年份唯一时并入，不并
// 翻拍)；其余种子不丢，编码进sid第19段，详情同集多章多线路标规格/做种/
// 来源、默认线路=做种与画质综合最佳(Remux/60GB+/CAM降权不自动选)，
// 章节backupUrls带其余磁力、resolveMedia variants列全部线路。合并纯
// 内存哈希O(n)不发请求、不阻塞首屏；补图只补合并后前24卡、单查兜底
// 封顶2条、批量请求封顶3秒，搜索软截止收紧，详情补图预算20->7秒且
// 线路随sid直出不联网补齐。缓存键cat4/search4/detail4/media3失效旧页。
 // 1.0.8 首页中文名/海报/真热度：维基批量(titles一次查12条)补海报+zh
 // langlinks中文名、TVmaze akas中文别名；有海报+中文名排前、英文无图
 // 降权且好条目>=12时不占推荐位；热度=做种数+新鲜度(added时间)排序，
 // catalog缓存18分->5分；score强制只认YTS真实
 // rating(0-10)，其余源一律清空不编造；补图单请求封顶2.5秒适配17秒
 // catalog预算；修remux/yts子预算阈值与17秒总预算冲突(旧阈值18/20秒
 // 导致只搜一源/镜像不容错)。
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
var DEADLINE=0,REQ_TIMEOUT=0; // REQ_TIMEOUT>0时单请求封顶(补图用)
function budgetLeft(){return DEADLINE?DEADLINE-Date.now():999999;}
function rawFetch(key,method,url,headers,body){
 if(circuitOpen(key))throw new Error(key+"冷却中");
 var cap=DEADLINE?Math.min(6000,budgetLeft()-500):12000; // 单源封顶6秒防一源吃掉17秒预算
 if(REQ_TIMEOUT)cap=Math.min(cap,REQ_TIMEOUT);
 if(cap<1200)throw new Error(key+"预算不足跳过");
 var resp;try{resp=host.fetch({method:method,url:url,headers:headers||{"User-Agent":UA},
  body:body||null,binary:false,anyStatus:true,followRedirects:true,timeoutMs:cap,limit:8388608});}catch(e){markFail(key,false);throw e;} // 网络异常不熔断(多镜像源还要换镜像);403/429才熔断30分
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
 var cut=t.search(/\b(3d|2160p|1080p|720p|480p|4k|uhd|webrip|web dl|web|bluray|remux|bdremux|bdrip|brrip|hdtv|dvdrip|x264|x265|h264|h265|hevc|avc|aac|ac3|ddp?\d|atmos|amzn|nf|hmax|dsnp|proper|repack|internal|limited|10bit|hdr10|hdr|dovi|dv|dolby|atmos|truehd|dts|eac3|ddp|av1|imax|multi|dubbed|subbed|multisubs)\b/i);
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
// ---- 多线路变体：同一片/集的多个种子，合并后详情可选，不丢 ----
function variantRecord(provider,hash,title,size,seeders,priv,trackers,added){
 return {provider:textOf(provider),hash:textOf(hash).toUpperCase(),
  title:textOf(title).substring(0,140),size:numOf(size),seeders:numOf(seeders),
  private:!!priv,trackers:priv?(trackers||[]):[],added:numOf(added)};}
function variantScore(v){
 var q=qualityOf(v.title).q,sc=Math.log(numOf(v.seeders)+1)/Math.LN10*100;
 sc+=q>=2160?30:q>=1080?25:q>=720?12:q>=480?5:0;
 if(isRemux(v.title))sc-=35; // 原盘留线路但不抢默认
 if(numOf(v.size)>=HUGE_BYTES)sc-=60;else if(numOf(v.size)>=BIG_WARN_BYTES)sc-=10;
 if(/\b3d\b/i.test(v.title))sc-=50;
 if(/\b(cam|hdcam|hdts|telesync|fullhd|rm4k|english|chinese|open matte|v2)\b/i.test(v.title))sc-=80; // 枪版不做默认
 if(/^JP/.test(v.hash))sc-=1000; // 荐片占位hash无磁力，有真种子时不做默认
 return sc;}
function sortVariants(list){
 var seen={},out=[],i;
 for(i=0;i<(list||[]).length;i++){var v=list[i];if(!v||!v.hash)continue;
  if(seen[v.hash]){if(numOf(v.seeders)>numOf(seen[v.hash].seeders))seen[v.hash]=v;continue;}
  seen[v.hash]=v;out.push(v);}
 out.sort(function(a,b){return variantScore(b)-variantScore(a);});
 return out.slice(0,12);}
function encodeVariants(list){
 return enc(JSON.stringify(sortVariants(list).map(function(v){
  return [v.provider,v.hash,v.title,numOf(v.size),numOf(v.seeders),v.private?1:0,
   v.private?(v.trackers||[]).join("\n"):"",numOf(v.added)];})));}
function decodeVariants(raw){
 if(!raw)return [];
 try{var arr=JSON.parse(decodeURIComponent(raw)),out=[],i;
  if(!Array.isArray(arr))return [];
  for(i=0;i<arr.length;i++){var a=arr[i];if(!Array.isArray(a)||!a[1])continue;
   out.push(variantRecord(a[0],a[1],a[2],a[3],a[4],a[5]==="1"||a[5]===1,
    a[6]?textOf(a[6]).split("\n"):[],a[7]));}
  return sortVariants(out);}catch(e){return [];}}
function publicVariants(list){
 return sortVariants(list).map(function(v){var pr=providerOf(v.provider),sp=specsOf(v.title);
  return {provider:v.provider,lineName:pr?pr.name:v.provider,hash:v.hash,
   title:v.title.substring(0,140),sizeBytes:numOf(v.size),sizeText:fmtSize(v.size),
   seeders:numOf(v.seeders),quality:sp.quality,qualityLabel:sp.qualityLabel,
   remux:isRemux(v.title),private:!!v.private,
   autoSelect:!isRemux(v.title)&&numOf(v.size)<HUGE_BYTES,
   remark:specLine(sp,fmtSize(v.size),numOf(v.seeders))+" · "+(pr?pr.name:v.provider)};});}
// 统一条目：{provider,title,hash,size,seeders,cover,year,desc,adult,variants?}
function dramaOf(it){
 if(!it||!it.hash||!it.title)return null;
 if(!it.adult&&(isAdult(it.title)||isAdult(it.category)))return null; // 默认搜索成人一律过滤不标非成人
 if(isUnplayableDisc(it.title))return null; // ISO/BDMV不能直播不放可播
 var p=providerOf(it.provider),pname=p?p.name:it.provider;
 var sp=specsOf(it.title);
 var year=textOf(it.year)||sp.year;
 var variants=sortVariants((it.variants&&it.variants.length)?it.variants:
  [variantRecord(it.provider,it.hash,it.title,it.size,it.seeders,it.private,it.trackers,it.added)]);
 var sid=[it.provider,it.hash,enc(it.title),String(numOf(it.size)),String(numOf(it.seeders)),
  enc(it.cover||""),enc(year),it.adult?"1":"0",isRemux(it.title)?"1":"0",
  enc(it.provider==="yts"&&numOf(it.score)>0&&numOf(it.score)<=10?it.score:""),
  enc(it.backdrop||""),enc(textOf(it.desc||"").substring(0,300)),
  enc((it.genres||[]).join("/")),enc(it.runtime||""),enc(it.language||""),
  it.private?"1":"0",enc(it.private?(it.trackers||[]).join("\n"):""),
  enc(it.zhTitle||""),String(numOf(it.added)),
  encodeVariants(variants)].join("|"); // 17=中文名 18=发布时间 19=多线路变体(详情可选)
 var size=fmtSize(it.size),seed=numOf(it.seeders);
 var remark=specLine(sp,size,seed)+" · "+pname+(variants.length>1?" · "+variants.length+"条线路":"");
 var clean=cleanTitle(it.title);
 var zh=textOf(it.zhTitle||"").replace(/^\s+|\s+$/g,"");
 var hasZh=/[\u4e00-\u9fff]/.test(zh)||/[\u4e00-\u9fff]/.test(clean);
 var disp=zh&&!/[\u4e00-\u9fff]/.test(clean)?zh+(year&&zh.indexOf(year)<0?" "+year:""):clean;
 var meta=[];if(it.genres&&it.genres.length)meta.push(it.genres.join("/"));
 if(it.runtime)meta.push(it.runtime+"分钟");if(it.language)meta.push(it.language);
 var warn=trafficWarning(it.size);
 var desc="【规格】"+specLine(sp,size,seed,14)+(meta.length?"\n【信息】"+meta.join(" · "):"")+
  (warn?"\n【流量】"+warn:"")+
  (textOf(it.desc)?"\n"+textOf(it.desc):"")+
  (variants.length>1?"\n【线路】共"+variants.length+"条种子，详情可选："+
   publicVariants(variants).slice(0,6).map(function(v){return v.remark;}).join("；"):"")+
  (disp!==clean?"\n原名："+clean:"")+(clean!==it.title?"\n原始标题："+it.title:"");
 return {id:host.dramaId(sid),source:host.source,sourceId:sid,
  title:disp,name:disp,origTitle:clean,zhTitle:zh,hasChinese:hasZh,desc:desc,intro:desc,
  cover:textOf(it.cover),coverUrl:textOf(it.cover),backdrop:textOf(it.backdrop||it.cover),backdropUrl:textOf(it.backdrop||it.cover),logo:"",
  channelName:pname,categoryName:it.adult?"成人":pname,remark:remark,
  totalEpisode:1,episodeCount:1,adult:!!it.adult,
  tags:sp.tags.concat(numOf(it.size)>=HUGE_BYTES?["大体积"]:[]).concat(it.genres||[]).slice(0,14),
  remux:isRemux(it.title),actors:[],actor:"",
  // score只认YTS真实rating，其余源不编造评分，只显真实做种/大小
  score:it.provider==="yts"&&numOf(it.score)>0&&numOf(it.score)<=10?String(numOf(it.score)):"",
  rating:it.provider==="yts"&&numOf(it.score)>0&&numOf(it.score)<=10?String(numOf(it.score)):"",
  views:"",heat:seed>0?String(seed):"",
  onlineDate:year,releaseStatus:remark,dyKind:/S\d{1,2}E\d{1,3}/i.test(it.title)?"series":"movie",lineName:pname,
  seeders:seed,addedAt:numOf(it.added),sizeBytes:numOf(it.size),sizeText:size,fileSize:size,specs:sp,
  warning:warn,trafficWarning:warn,private:!!it.private,
  variants:publicVariants(variants),variantCount:variants.length,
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
function metaQueryOf(title){return textOf(title).replace(/\bS\d{1,2}E\d{1,3}\b/i,"").replace(/\b\d{1,2}x\d{2,3}\b/,"").replace(/第\s*\d+\s*[季集话話]/g,"")
 .replace(/\b(19|20)\d{2}\b/,"").replace(/\(\s*\)|\[\s*\]/g,"").replace(/[\[\]()]+/g," ")
 .replace(/\s+/g," ").replace(/^[\s\-–—:：]+|[\s\-–—:：]+$/g,"");}
function metaCacheGet(q){var hit=cacheGet("magnetagg-meta3:"+q);
 if(hit&&hit.at&&Date.now()-hit.at<((hit.url||hit.zh)?1209600000:43200000))return hit;return null;}
function metaCacheSet(q,meta,hadError){
 if(meta.url||meta.zh)cacheSet("magnetagg-meta3:"+q,{at:Date.now(),url:meta.url||"",zh:meta.zh||""},1209600000);
 else if(!hadError)cacheSet("magnetagg-meta3:"+q,{at:Date.now(),url:"",zh:""},43200000);}
// 维基批量补图+中文名：titles一次查12条，prop=pageimages|langlinks(zh)，
// 一次请求顶旧版12次串行单查，17秒catalog预算内补得起前排
function wikiBatchMeta(queries){
 var out={},i;
 for(i=0;i<queries.length;i+=12){
  if(budgetLeft()<3000)break;
  var chunk=queries.slice(i,i+12),hadError=false,pages={};
  REQ_TIMEOUT=3000;
  try{
   var d=fetchJson("wiki","GET","https://en.wikipedia.org/w/api.php?action=query&redirects=1"+
    "&titles="+enc(chunk.join("|"))+"&prop=pageimages|langlinks&piprop=thumbnail"+
    "&pithumbsize=400&lllang=zh&lllimit=5&format=json",
    {"User-Agent":UA,"Accept":"application/json"},null);
   pages=isRecord(d.query)&&isRecord(d.query.pages)?d.query.pages:{};
  }catch(e){hadError=true;}
  REQ_TIMEOUT=0;
  var k,j;
  for(j=0;j<chunk.length;j++){
   var meta={url:"",zh:""},exact=null,fuzzy=null;
   for(k in pages){var pg=pages[k];if(!isRecord(pg))continue;
    // 批量页必须精确标题优先，防 Dune 串到 Dune Part Two 的中文名/海报
    if(textOf(pg.title).toLowerCase()===chunk[j].toLowerCase())exact=pg;
    else if(!fuzzy&&coverTitleMatch(chunk[j],pg.title))fuzzy=pg;}
   var chosen=exact||fuzzy;
   if(chosen){var pg=chosen;
    if(isRecord(pg.thumbnail)&&pg.thumbnail.source)meta.url=textOf(pg.thumbnail.source);
    var ll=Array.isArray(pg.langlinks)?pg.langlinks:[],li;
    for(li=0;li<ll.length;li++)if(ll[li]&&/[\u4e00-\u9fff]/.test(textOf(ll[li]["*"])))
     {meta.zh=textOf(ll[li]["*"]);break;}}
   out[chunk[j]]=meta;if(meta.url||meta.zh)metaCacheSet(chunk[j],meta,false);} // 批量精确标题未命中不写负缓存，留单查搜索兜底
 }
 return out;
}
// 英文维基无海报时用已补到的中文名查中文维基海报(常有本地上传海报)
function wikiZhCoverBatch(items){
 var cand=[],i;
 for(i=0;i<items.length&&cand.length<12;i++)
  if(items[i].zhTitle&&!items[i].cover)cand.push(items[i]);
 if(!cand.length||budgetLeft()<3000||circuitOpen("wiki"))return;
 var titles=cand.map(function(x){return x.zhTitle;});
 REQ_TIMEOUT=3000;
 try{
  var d=fetchJson("wiki","GET","https://zh.wikipedia.org/w/api.php?action=query&redirects=1"+
   "&titles="+enc(titles.join("|"))+"&prop=pageimages&piprop=thumbnail&pithumbsize=400&format=json",
   {"User-Agent":UA,"Accept":"application/json"},null);
  var pages=isRecord(d.query)&&isRecord(d.query.pages)?d.query.pages:{},k;
  for(i=0;i<cand.length;i++)for(k in pages){var pg=pages[k];
   if(isRecord(pg)&&isRecord(pg.thumbnail)&&pg.thumbnail.source&&
      textOf(pg.title).replace(/\s*[（(]消歧[义義][)）]\s*$/,"")===cand[i].zhTitle){
    applyMeta(cand[i],{url:textOf(pg.thumbnail.source),zh:cand[i].zhTitle});
    metaCacheSet(cand[i]._metaQ,{url:cand[i].cover,zh:cand[i].zhTitle},false);break;}}
 }catch(e){}
 REQ_TIMEOUT=0;
}
function tvmazeMeta(q){
 var meta={url:"",zh:""};
 REQ_TIMEOUT=2500;
 try{var tv=fetchJson("tvmaze","GET","https://api.tvmaze.com/singlesearch/shows?q="+enc(q)+"&embed=akas",
  {"User-Agent":UA,"Accept":"application/json"},null);
  if(isRecord(tv)&&coverTitleMatch(q,tv.name)){
   if(isRecord(tv.image)&&(tv.image.medium||tv.image.original))
    meta.url=textOf(tv.image.original||tv.image.medium);
   var akas=isRecord(tv._embedded)&&Array.isArray(tv._embedded.akas)?tv._embedded.akas:[],i;
   for(i=0;i<akas.length;i++){var nm=textOf(akas[i]&&akas[i].name);
    if(/[\u4e00-\u9fff]/.test(nm)){meta.zh=nm;break;}}}
 }catch(e){meta.error=true;}
 REQ_TIMEOUT=0;return meta;
}
function wikiSearchMeta(q){
 var meta={url:"",zh:""},lang=/[\u4e00-\u9fff]/.test(q)?"zh":"en";
 REQ_TIMEOUT=2500;
 try{
  var d=fetchJson("wiki","GET","https://"+lang+".wikipedia.org/w/api.php?action=query"+
   "&generator=search&gsrsearch="+enc(q)+"&gsrlimit=3&prop=pageimages|langlinks"+
   "&piprop=thumbnail&pithumbsize=400&lllang=zh&lllimit=5&format=json",
   {"User-Agent":UA,"Accept":"application/json"},null);
  var pages=isRecord(d.query)&&isRecord(d.query.pages)?d.query.pages:{},k;
  for(k in pages){var pg=pages[k];
   if(!isRecord(pg)||!coverTitleMatch(q,pg.title))continue;
   if(isRecord(pg.thumbnail)&&pg.thumbnail.source)meta.url=textOf(pg.thumbnail.source);
   var ll=Array.isArray(pg.langlinks)?pg.langlinks:[],li;
   for(li=0;li<ll.length;li++)if(ll[li]&&/[\u4e00-\u9fff]/.test(textOf(ll[li]["*"])))
    {meta.zh=textOf(ll[li]["*"]);break;}
   break;}
 }catch(e){meta.error=true;}
 REQ_TIMEOUT=0;return meta;
}
function metaOf(title,forceTv){
 var q=metaQueryOf(title);if(q.length<2)return {url:"",zh:""};
 var hit=metaCacheGet(q);if(hit)return {url:hit.url||"",zh:hit.zh||""};
 var meta={url:"",zh:""},hadError=false;
 if(forceTv||/\bS\d{1,2}E\d{1,3}\b/i.test(textOf(title))){
  meta=tvmazeMeta(q);if(meta.error)hadError=true;}
 if((!meta.url||!meta.zh)&&budgetLeft()>3500&&!circuitOpen("wiki")){
  var w=wikiSearchMeta(q);if(w.error)hadError=true;
  if(!meta.url)meta.url=w.url;if(!meta.zh)meta.zh=w.zh;}
 metaCacheSet(q,meta,hadError);
 return meta;
}
function wikiCover(title,forceTv){return metaOf(title,forceTv).url;}
function applyMeta(item,meta){
 if(!meta)return;
 if(meta.url&&!item.cover){item.cover=meta.url;item.coverUrl=meta.url;
  if(!item.backdrop){item.backdrop=meta.url;item.backdropUrl=meta.url;}}
 if(meta.zh&&!item.zhTitle){meta.zh=meta.zh.replace(/\s*[（(]消歧[义義][)）]\s*$/,"");item.zhTitle=meta.zh;item.hasChinese=true;
  if(!/[\u4e00-\u9fff]/.test(item.origTitle||item.title)){
   var yr=/\b(19|20)\d{2}\b/.exec(item.origTitle||"");
   item.title=meta.zh+(yr&&meta.zh.indexOf(yr[0])<0?" "+yr[0]:"");item.name=item.title;}}
 // 海报/中文名回写sid(5/17)，进详情不丢
 var pp=textOf(item.sourceId).split("|");while(pp.length<20)pp.push("");
 if(item.cover)pp[5]=enc(item.cover);
 if(item.cover&&!pp[10])pp[10]=enc(item.cover);
 if(item.zhTitle)pp[17]=enc(item.zhTitle);
 item.sourceId=pp.join("|");item.id=host.dramaId(item.sourceId);
}
// 热度=做种数(log压缩防单条碾压)+新鲜度(30天内线性衰减)+当年小加成
function heatOf(d){
 var h=Math.log((numOf(d.seeders)||0)+1)/Math.LN10*100;
 var added=numOf(d.addedAt);
 if(added>0){var ageDays=(Date.now()-added*1000)/86400000;
  if(ageDays<30)h+=Math.max(0,30-Math.max(0,ageDays))*2;}
 var yr=numOf(textOf(d.onlineDate));var cy=new Date().getFullYear();
 if(yr===cy)h+=10;else if(yr===cy-1)h+=5;
 return h;
}
// 档位：0=海报+中文名 1=只有海报 2=只有中文名(仍灰占位) 3=英文无图
function tierOf(d){var c=d.cover?1:0,z=d.hasChinese?1:0;
 return c&&z?0:(c?1:(z?2:3));}
function rankOf(d){return heatOf(d)+[120,60,40,-80][tierOf(d)];}
function supplementCovers(items,limit,forceTv){
 // 候选=缺海报或缺中文名(成人不补)，按热度优先补前排
 var cand=[],i,window=items.slice(0,36); // 只补展示窗内卡片，不为垫底条目烧预算
 for(i=0;i<window.length;i++)
  if(!window[i].adult&&(!window[i].cover||!window[i].hasChinese))cand.push(window[i]);
 // 按预估排名(热度+档位加成)优先补将要展示的条目
 // 补图优先级：有海报缺中文名(批量维基一查即齐) > 有中文名缺海报 > 英文无图
 cand.sort(function(a,b){
  var pa=a.cover&&!a.hasChinese?0:(!a.cover&&a.hasChinese?1:2);
  var pb=b.cover&&!b.hasChinese?0:(!b.cover&&b.hasChinese?1:2);
  return pa!==pb?pa-pb:rankOf(b)-rankOf(a);});
 cand=cand.slice(0,limit);
 if(!cand.length)return items;
 // 1)缓存命中直接用；2)英文标题维基批量一次查12条
 var needBatch=[],seenQ={};
 for(i=0;i<cand.length;i++){
  var q=metaQueryOf(cand[i].origTitle||cand[i].title);
  cand[i]._metaQ=q;
  var hit=q.length>=2?metaCacheGet(q):null;
  if(hit)applyMeta(cand[i],{url:hit.url||"",zh:hit.zh||""});
  else if(q.length>=2&&!seenQ[q]){seenQ[q]=true;needBatch.push(q);}}
 var english=needBatch.filter(function(q){return !/[\u4e00-\u9fff]/.test(q);});
 if(english.length&&budgetLeft()>3000&&!circuitOpen("wiki")){
  var got=wikiBatchMeta(english);
  for(i=0;i<cand.length;i++)if(got[cand[i]._metaQ])applyMeta(cand[i],got[cand[i]._metaQ]);}
 if(budgetLeft()>6000)wikiZhCoverBatch(cand);
 // 3)仍缺的按热度单查兜底(TVmaze剧集别名/维基搜索)，封顶4条防烧预算
 var fallback=0;
 for(i=0;i<cand.length&&fallback<2;i++){ // 单查兜底封顶2条防拖慢首屏
  if(budgetLeft()<6000)break; // 兜底单查只在预算宽裕时，超时跳过先显示
  if(cand[i].cover&&cand[i].hasChinese)continue;
  if(cand[i].cover&&!/[\u4e00-\u9fff]/.test(cand[i]._metaQ||"")&&fallback>=2)continue;
  fallback++;
  applyMeta(cand[i],metaOf(cand[i].origTitle||cand[i].title,forceTv));}
 for(i=0;i<cand.length;i++)delete cand[i]._metaQ;
 return items;
}
// ---- 重复资源合并：同片/同集多变体只出一张卡，其余进详情线路 ----
// 季集键：S01E02 / 1x02 / Season1 Episode2 / 第1季第2集 / 第2集 / EP02
// 统一；整季包 S01/Season 1 COMPLETE 单独成键，不与单集混并
function seKeyOf(title,provider){
 var t=" "+textOf(title).replace(/[._]+/g," ")+" ",m;
 m=/\bS(\d{1,2})\s*E(\d{1,3})(?:\s*-?\s*E(\d{1,3}))?\b/i.exec(t);
 if(m)return "s"+numOf(m[1])+"e"+numOf(m[2])+(m[3]?"-"+numOf(m[3]):"");
 m=/第\s*(\d{1,2})\s*季\s*第\s*(\d{1,3})\s*[集话話]/.exec(t);
 if(m)return "s"+numOf(m[1])+"e"+numOf(m[2]);
 m=/\bseason\s*(\d{1,2})\b[^a-z0-9]{0,12}\bepisode\s*(\d{1,3})\b/i.exec(t);
 if(m)return "s"+numOf(m[1])+"e"+numOf(m[2]);
 m=/\b(\d{1,2})x(\d{2,3})\b/.exec(t);
 if(m)return "s"+numOf(m[1])+"e"+numOf(m[2]);
 m=/第\s*(\d{1,3})\s*[集话話]/.exec(t);
 if(m)return "s1e"+numOf(m[1]); // 无季号集号按第1季与S01E01对齐
 m=/\bS(\d{1,2})\b(?!\s*E\d)/i.exec(t);
 if(m)return "s"+numOf(m[1])+"pack";
 m=/\bseason\s*(\d{1,2})\b/i.exec(t);
 if(m)return "s"+numOf(m[1])+"pack";
 m=/\bEP\s*(\d{1,3})\b/i.exec(t);
 if(m)return "s1e"+numOf(m[1]);
 if(provider==="nyaa"||provider==="dmhy"||provider==="tosho"){
  m=/\s-\s(\d{1,3})(\s|\[|\(|$)/.exec(textOf(title).replace(/^\s*\[[^\]]*\]\s*/,""));
  if(m)return "s1e"+numOf(m[1]);}
 return "";}
function yearOfDrama(d){
 var y=textOf(d.onlineDate);if(/^(19|20)\d{2}$/.test(y))return y;
 var all=textOf(d.origTitle||d.title).match(/\b(19|20)\d{2}\b/g);
 return all?all[all.length-1]:"";} // 末个年份为发行年(1917(2019)不误判)
// 规范化片名：去年份/季集/版本/规格词/冠词/标点；Part One=无后缀，
// Part Two/第二部统一 part2 不与第一部混并
function normBase(s,year){
 var t=" "+textOf(s).toLowerCase()+" ";
 t=t.replace(/\[[^\]]*\]|\([^)]*\)|【[^】]*】/g," ");
 t=t.replace(/第\s*一\s*部|part\s*(one|1)\b/g," ");
 t=t.replace(/第\s*二\s*部|part\s*(two|2)\b/g," part2 ");
 t=t.replace(/第\s*三\s*部|part\s*(three|3)\b/g," part3 ");
 t=t.replace(/第\s*四\s*部|part\s*(four|4)\b/g," part4 ");
 t=t.replace(/\bs\d{1,2}\s*e\d{1,3}\b.*$/," "); // 集号后集名不进键
 t=t.replace(/\b\d{1,2}x\d{2,3}\b.*$/," ");
 t=t.replace(/第\s*\d+\s*[集话話].*$/," ");
 t=t.replace(/\b\d{1,2}x\d{2,3}\b/g," ");
 t=t.replace(/\bseason\s*\d{1,2}\b|\bepisode\s*\d{1,3}\b|\bs\d{1,2}\b|\bep\s*\d{1,3}\b/g," ");
 t=t.replace(/第\s*\d+\s*[季集话話]/g," ");
 if(year)t=t.replace(new RegExp("\\b"+year+"\\b")," ");
 else t=t.replace(/\b(19|20)\d{2}\b(?![\s\S]*\b(19|20)\d{2}\b)/," ");
 t=t.replace(/\b(2160p|1080p|720p|480p|4k|uhd|bluray|blu ray|bdrip|brrip|webrip|web dl|web|hdtv|dvdrip|remux|bdremux|x264|x265|h264|h265|hevc|avc|av1|aac|ac3|eac3|ddp|atmos|truehd|dts|hdr10|hdr|dovi|dv|dolby|vision|imax|extended|uncut|remastered|anniversary|director'?s cut|complete|proper|repack|internal|limited|multi|multisubs|dubbed|subbed|nordic|hc|3d|10bit|amzn|nf|hmax|dsnp|cam|hdcam|hdts|telesync|fullhd|rm4k|english|chinese|open matte|v2)\b/g," ");
 t=t.replace(/^\s*(the|a|an)\s+/," ");
 t=t.replace(/[^a-z0-9\u4e00-\u9fff]+/g,"");
 return t;}
function mergeNamesOf(d,year){
 var names=[],seen={},parts=textOf(d.origTitle||d.title).split(/[\/|／]/),i;
 function add(raw){var n=normBase(raw,year);
  if(n.length>=2&&!seen[n]){seen[n]=true;names.push(n);}}
 for(i=0;i<parts.length;i++)add(parts[i]);
 if(d.zhTitle)add(d.zhTitle);
 if(/[\u4e00-\u9fff]/.test(textOf(d.title)))add(d.title);
 return names;}
function mergeGroup(members){
 if(members.length===1)return members[0];
 var variants=[],i,j;
 for(i=0;i<members.length;i++){
  var vs=members[i].variants&&members[i].variants.length?members[i].variants:
   [{provider:textOf(members[i].sourceId).split("|")[0],
     hash:textOf(members[i].sourceId).split("|")[1],title:members[i].origTitle,
     sizeBytes:members[i].sizeBytes,seeders:members[i].seeders,private:members[i].private}];
  for(j=0;j<vs.length;j++)variants.push(variantRecord(vs[j].provider,vs[j].hash,
   vs[j].title,numOf(vs[j].sizeBytes!==undefined?vs[j].sizeBytes:vs[j].size),
   vs[j].seeders,vs[j].private,vs[j].trackers,vs[j].added));}
 variants=sortVariants(variants);
 var primary=variants[0];
 // 元数据捐赠者：有海报+中文名+YTS评分优先
 var donor=members[0],bestMeta=-1;
 for(i=0;i<members.length;i++){var ms=(members[i].cover?2:0)+(members[i].hasChinese?2:0)+
   (members[i].score?2:0)+(members[i].backdrop?1:0);
  if(ms>bestMeta){bestMeta=ms;donor=members[i];}}
 var year="",added=0;
 for(i=0;i<members.length;i++){if(!year)year=yearOfDrama(members[i]);
  added=Math.max(added,numOf(members[i].addedAt));}
 var rebuilt=dramaOf({provider:primary.provider,hash:primary.hash,title:primary.title,
  size:primary.size,seeders:primary.seeders,private:primary.private,
  trackers:primary.trackers,added:added||primary.added,cover:donor.cover,
  backdrop:donor.backdrop,year:year,adult:donor.adult,zhTitle:donor.zhTitle,
  score:donor.score,desc:donor.desc,genres:[],runtime:"",language:"",
  variants:variants});
 if(!rebuilt)return donor;
 if(donor.cover)applyMeta(rebuilt,{url:donor.cover,zh:donor.zhTitle});
 else if(donor.zhTitle)applyMeta(rebuilt,{zh:donor.zhTitle});
 if(!rebuilt.score&&donor.score){rebuilt.score=donor.score;rebuilt.rating=donor.score;}
 var tagSeen={},tags=[];
 for(i=0;i<members.length;i++)for(j=0;j<(members[i].tags||[]).length;j++)
  if(!tagSeen[members[i].tags[j]]){tagSeen[members[i].tags[j]]=true;tags.push(members[i].tags[j]);}
 rebuilt.tags=tags.slice(0,14);
 rebuilt.addedAt=added;
 // 线路缓存：旧sid(无19段)进详情也能按hash找回多线路，不联网
 cacheSet("magnetagg-lines:"+primary.hash,{at:Date.now(),variants:variants},86400000);
 return rebuilt;}
// 纯内存并查集合并，O(n)不发请求；无年份组仅当同名同季集年份唯一时并入
function mergeDramas(items){
 if(!items||items.length<2)return items||[];
 var n=items.length,parent=[],info=[],i,j;
 for(i=0;i<n;i++){parent.push(i);
  var yr=yearOfDrama(items[i]);
  info.push({year:yr,se:seKeyOf(items[i].origTitle||items[i].title,
   textOf(items[i].sourceId).split("|")[0]),names:mergeNamesOf(items[i],yr),
   adult:!!items[i].adult});}
 function find(x){while(parent[x]!==x){parent[x]=parent[parent[x]];x=parent[x];}return x;}
 function union(a,b){a=find(a);b=find(b);if(a!==b)parent[b]=a;}
 var byKey={};
 for(i=0;i<n;i++)for(j=0;j<info[i].names.length;j++){
  var k=(info[i].adult?"A":"")+"|"+info[i].se+"|"+info[i].year+"|"+info[i].names[j];
  if(byKey[k]!==undefined)union(byKey[k],i);else byKey[k]=i;}
 // 无年份并入唯一年份组(翻拍同名多年份时不猜，保持独立卡)
 var yearless={},yeared={};
 for(i=0;i<n;i++)for(j=0;j<info[i].names.length;j++){
  var bk=(info[i].adult?"A":"")+"|"+info[i].se+"|"+info[i].names[j];
  if(info[i].year){yeared[bk]=yeared[bk]||{};yeared[bk][info[i].year]=i;}
  else yearless[bk]=i;}
 for(var bk2 in yearless){var ys=yeared[bk2];if(!ys)continue;
  var yk=Object.keys(ys);if(yk.length===1)union(ys[yk[0]],yearless[bk2]);}
 var groups={},order=[];
 for(i=0;i<n;i++){var r=find(i);
  if(!groups[r]){groups[r]=[];order.push(r);}groups[r].push(items[i]);}
 var out=[];
 for(i=0;i<order.length;i++)out.push(mergeGroup(groups[order[i]]));
 return out;}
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
   added:Date.parse(textOf(h.date||h.createdAt||""))/1000||numOf(h.timestamp),
   category:textOf(h.category),trackers:kmi.trackers,private:kmi.private});}
 return out;
}
function apibayItems(list,adultOnly){var out=[],i;list=Array.isArray(list)?list:[];
 for(i=0;i<list.length;i++){var it=list[i],cat=textOf(it.category);
  if(!it.info_hash||it.info_hash==="0000000000000000000000000000000000000000")continue;
  if(adultOnly?(cat.charAt(0)!=="5"):(cat.charAt(0)==="5"))continue; // 5xx=成人，默认过滤
  out.push({provider:"apibay",title:textOf(it.name),hash:textOf(it.info_hash).toUpperCase(),
   size:numOf(it.size),seeders:numOf(it.seeders),adult:!!adultOnly,added:numOf(it.added)});}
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
   seeders:numOf(xmlTag(b,"nyaa:seeders")),category:xmlTag(b,"nyaa:category"),
   added:Date.parse(xmlTag(b,"pubDate"))/1000||0});}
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
 // 每片一张卡、全部torrent变体保留为详情线路(1.0.9)，默认=做种/画质最佳
 for(i=0;i<movies.length;i++){var mv=movies[i],tors=Array.isArray(mv.torrents)?mv.torrents:[],best=null,bestScore=-1e9,variants=[];
  for(j=0;j<tors.length;j++){var t=tors[j];if(!t.hash)continue;
   var vt=textOf(mv.title_long||mv.title)+" "+textOf(t.quality)+" "+textOf(t.type||"");
   variants.push(variantRecord("yts",t.hash,vt,t.size_bytes,t.seeds,false,[],t.date_uploaded_unix));
   var sc=variantScore(variants[variants.length-1]);
   if(sc>bestScore){bestScore=sc;best=t;}}
  if(best)out.push({provider:"yts",title:textOf(mv.title_long||mv.title)+" "+textOf(best.quality)+" "+textOf(best.type||""),
   hash:textOf(best.hash).toUpperCase(),size:numOf(best.size_bytes),seeders:numOf(best.seeds),
   added:numOf(best.date_uploaded_unix),variants:variants,
   cover:textOf(mv.large_cover_image||mv.medium_cover_image),year:textOf(mv.year),
   backdrop:textOf(mv.background_image_original||mv.background_image||""),
   score:numOf(mv.rating),genres:Array.isArray(mv.genres)?mv.genres:[],
   runtime:numOf(mv.runtime),language:textOf(mv.language||""),
   desc:textOf(mv.summary_full||mv.summary||"")});}
 return out;}
function ytsFetch(query){
 // 镜像串行容错：新主域 movies-api.accel.li 优先，旧域名 301 跟随，403/429 熔断即停
 var lastErr=null,i,t0=Date.now();
 for(i=0;i<YTS_HOSTS.length;i++){
  if(i>0&&(Date.now()-t0>10000||budgetLeft()<7000))break; // 镜像容错须适配17秒catalog预算
  try{return fetchJson("yts","GET",YTS_HOSTS[i]+"/api/v2/list_movies.json?"+query,
   {"User-Agent":UA,"Accept":"application/json"},null);}
  catch(e){lastErr=e;if(circuitOpen("yts")||budgetLeft()<5000)break;}}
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
 for(i=0;i<hosts.length;i++){if(i>0&&(Date.now()-t0>10000||budgetLeft()<7000))break;try{
  var d=fetchJson("bitsearch","GET",hosts[i]+"/api/v1/search?q="+enc(q)+"&limit=50&sort=seeders&order=desc",
   {"User-Agent":UA,"Accept":"application/json"},null);
  var list=Array.isArray(d)?d:(d.results||d.data||d.torrents||[]),out=[],j;
  for(j=0;j<list.length;j++){var it=list[j],hash=textOf(it.infoHash||it.info_hash||it.hash||hashOf(it.magnet||""));
   if(hash&&!isAdult(it.category)){var bmi=magnetInfo(it.magnet||"");
    out.push({provider:"bitsearch",title:textOf(it.title||it.name),category:textOf(it.category),
     hash:hash.toUpperCase(),size:numOf(it.size||it.size_bytes||it.bytes),seeders:numOf(it.seeders||it.seeds),
     trackers:bmi.trackers,private:!!(it.private||bmi.private)});}}
  return out;}catch(e){last=e;if(circuitOpen("bitsearch")||/HTTP 5\d\d/.test(e.message))break;}} // 5xx镜像同后端不重试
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
   if(all.length>=30||(si>0&&budgetLeft()<6500))break; // 预留补图预算(适配17秒总预算)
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
 var key=catKeyOf(category),cacheKey="magnetagg-cat4:"+key+":"+page,hit=cacheGet(cacheKey);
 if(hit&&hit.at&&Date.now()-hit.at<300000)return hit.data; // 热度短缓存5分，每日每时每分最新
 var keys=key==="all"?["yts","apibay","nyaa","knaben"]:[key];
 var items=[],seen={},lastErr=null,i,j;
 for(i=0;i<keys.length;i++){
  if(items.length>=60||(items.length>=16&&budgetLeft()<9000)||(items.length>=1&&budgetLeft()<5000))break; // 先显示已到源，留补图预算不串行等全部源
  try{var got=dramasOf(latestOf(keys[i],page));
   for(j=0;j<got.length;j++){var dk=got[j].sourceId.split("|")[1];
    if(!seen[dk]){seen[dk]=true;items.push(got[j]);}}
  }catch(e){lastErr=e;}
 }
 if(!items.length)throw lastErr||new Error("磁力聚合暂无内容，请用搜索");
 // 合并重复卡(纯内存不发请求)：同片/同集多变体一张卡，其余进详情线路
 items=mergeDramas(items);
 items.sort(function(a,b){return rankOf(b)-rankOf(a);});
 items=items.slice(0,60);
 // 补中文名/海报只补合并后前24卡(批量维基)，超时跳过不拖慢首屏
 if(key!=="adult"&&budgetLeft()>3500)
  supplementCovers(items,24,key==="series"||key==="anime");
 // 补到中文名后再合并一轮(中英同片靠zhTitle对齐)，仍纯内存
 items=mergeDramas(items);
 items.sort(function(a,b){return rankOf(b)-rankOf(a);});
 // 英文无图不占推荐位：好条目够12条时直接剔除档2，不够才垫底保留
 if(key!=="adult"&&key!=="remux"){
  var withCover=items.filter(function(x){return tierOf(x)<=1;}).length;
  var notBare=items.filter(function(x){return tierOf(x)<=2;}).length;
  items=items.filter(function(x){var t=tierOf(x);
   if(t<=1)return true;
   if(t===2)return withCover<12||numOf(x.seeders)>=300; // 热门中文无图保留(最新热度)
   return notBare<12;});} // 英文无图:好条目够数直接剔除,不占推荐位
 items=items.slice(0,40);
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
 DEADLINE=Date.now()+34000; // 搜索总预算收紧，软截止先返回已到源
 try{return searchInner(page,query);}finally{DEADLINE=0;}
}
function searchInner(page,query){
 var q=textOf(query).replace(/^\s+|\s+$/g,""),onlyRemux=/原盘|remux/i.test(q);
 if(onlyRemux)q=(q.replace(/原盘|只看|remux/gi,"").replace(/\s+/g," ").replace(/^\s+|\s+$/g,"")+" Remux").replace(/^\s+|\s+$/g,"");
 if(!q)throw new Error("请输入搜索关键词");
 var cacheKey="magnetagg-search4:"+q,hit=cacheGet(cacheKey);
 if(hit&&hit.at&&Date.now()-hit.at<300000)return hit.data; // 搜索缓存5分(做种热度实时)
 // 串行逐源搜索（不并发刷站），未配置源直接跳过，infohash 去重，做种数排序
 var items=[],seen={},lastErr=null,i,j,tStart=Date.now();
 // 高价值源先行(配置源->Knaben->YTS->海盗湾)，已到结果先合并显示，
 // 不串行等全部11源；软截止超时跳过剩余源
 var order=["pansou","jianpian","jackett","knaben","yts","apibay","nyaa",
  "bitsearch","bt4g","dmhy","tosho"];
 for(i=0;i<order.length;i++){
  var elapsed=Date.now()-tStart;
  if(items.length>=70||(items.length>=45&&elapsed>6000)||elapsed>30000||
   (items.length>=1&&elapsed>24000)||(items.length>=12&&elapsed>16000)||
   (items.length>=30&&elapsed>10000))break; // 原始条数够合并就停，不等全部源
  var key=order[i];
  try{var got=dramasOf(SEARCHERS[key](q));
   for(j=0;j<got.length;j++){var dk=got[j].sourceId.split("|")[1];
    if(!seen[dk]){seen[dk]=true;items.push(got[j]);}}
  }catch(e){lastErr=e;}
 }
 if(!items.length)throw lastErr||new Error("没有搜到磁力资源");
 if(onlyRemux)items=items.filter(function(x){return x.remux;});
 // 合并重复卡(纯内存)：搜索结果同片多变体只出一张，其余进详情线路
 items=mergeDramas(items);
 items.sort(function(a,b){return rankOf(b)-rankOf(a);});
 items=items.slice(0,60);
 if(budgetLeft()>4000)supplementCovers(items,12);
 items=mergeDramas(items); // 中文名补齐后中英同片再并一轮
 items.sort(function(a,b){return rankOf(b)-rankOf(a);});
 items=items.slice(0,40);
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
 var hit=cacheGet("magnetagg-search4:"+q),out=[],seen={},i;
 function pushTitles(list){for(var j=0;j<list.length&&out.length<10;j++){
  var t=list[j].title;if(t&&!seen[t]){seen[t]=true;out.push(t);}}}
 if(hit&&hit.at&&Date.now()-hit.at<300000&&hit.data){pushTitles(hit.data.items||[]);return out;}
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
  trackers:p[16]?decodeURIComponent(p[16]).split("\n"):[],
  zhTitle:p[17]?decodeURIComponent(p[17]):"",added:numOf(p[18]),
  variants:decodeVariants(p[19]||"")};}
function detail(sourceId){
 DEADLINE=0; // 防search/catalog预算泄漏进详情
 try{return detailInner(sourceId);}finally{DEADLINE=0;}
}
function detailInner(sourceId){
 var sid=textOf(sourceId),it=parseSid(sid);
 if(!it.hash)throw new Error("磁力条目无效");
 var cacheKey="magnetagg-detail4:"+sid,hit=cacheGet(cacheKey);
 if(hit&&hit.at&&Date.now()-hit.at<900000)return hit.data; // 详情缓存15分
 var drama=dramaOf(it);
 if(!drama)throw new Error("磁力条目无效");
 if((!drama.cover||!drama.hasChinese)&&!drama.adult){DEADLINE=Date.now()+7000; // 详情补图限时7秒，线路随sid直出不联网
  try{applyMeta(drama,metaOf(drama.origTitle||drama.title,drama.dyKind==="series"));
   sid=drama.sourceId;}catch(e){}
  DEADLINE=0;}
 var chapters=[],i;
 // 多线路：sid第19段变体直出；旧sid无变体时查合并线路缓存，均不联网补齐
 var variants=sortVariants(it.variants||[]);
 if(variants.length<=1){
  var lc=cacheGet("magnetagg-lines:"+it.hash);
  if(lc&&lc.variants&&lc.variants.length>1)variants=sortVariants(lc.variants);}
 var realVariants=variants.filter(function(v){return !/^JP/.test(v.hash);});
 if(it.provider==="jianpian"&&it.hash.indexOf("JP")===0&&!realVariants.length){
  var eps=jianpianDetail(it.hash.substring(2));
  if(!eps.length)throw new Error("荐片暂无磁力线路");
  for(i=0;i<eps.length;i++)chapters.push(chapterOf(sid,drama,i,eps[i].title,eps[i].url));
 }else if(realVariants.length){
  // 同集多章多线路：每条种子一章，标规格/做种/来源，首章=默认线路；
  // backupUrls带其余磁力供宿主失败切换，resolveMedia variants列全部
  var se=seKeyOf(it.title,it.provider);
  var seLabel=/^s(\d+)e(\d+)/.exec(se)?("S"+("0"+RegExp.$1).slice(-2)+"E"+("0"+RegExp.$2).slice(-2)+" · "):
   /^ep(\d+)/.exec(se)?("第"+RegExp.$1+"集 · "):"";
  var magnets=realVariants.map(function(v){
   return magnetOf(v.hash,v.title,v.trackers,v.private);});
  for(i=0;i<realVariants.length;i++){var v=realVariants[i],pr=providerOf(v.provider);
   var vsp=specsOf(v.title);
   var ctitle=seLabel+"线路"+(i+1)+(i===0?"(默认)":"")+" · "+
    specLine(vsp,fmtSize(v.size),numOf(v.seeders))+" · "+(pr?pr.name:v.provider);
   chapters.push(chapterOf(sid,drama,i,ctitle,magnets[i],v,
    magnets.filter(function(_,mi){return mi!==i;}).slice(0,5)));}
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
function chapterOf(sid,drama,idx,title,url,variant,backups){
 var vsp=variant?specsOf(variant.title):drama.specs;
 var vsize=variant?numOf(variant.size):numOf(drama.sizeBytes);
 var vwarn=trafficWarning(vsize);
 var pr=variant?providerOf(variant.provider):null;
 return {id:host.chapterId(sid,String(idx+1)),source:host.source,
  sourceId:sid+":"+(idx+1),dramaSourceId:sid,title:title,
  currentEpisode:idx+1,episodeIndex:idx+1,videoUrl:url,backupUrls:backups||[],duration:0,
  cover:drama.cover,locked:false,isLocked:false,unlockRequired:false,playable:true,
  adult:!!drama.adult,sizeBytes:vsize,sizeText:fmtSize(vsize)||drama.sizeText||"",
  warning:vwarn||drama.warning||"",trafficWarning:vwarn||drama.warning||"",
  autoSelect:variant?!isRemux(variant.title)&&vsize<HUGE_BYTES:drama.autoSelect!==false,
  remux:variant?isRemux(variant.title):!!drama.remux,
  private:variant?!!variant.private:!!drama.private,
  seeders:variant?numOf(variant.seeders):numOf(drama.seeders),
  variantTitle:variant?variant.title:"",
  specs:vsp,tags:vsp?vsp.tags:drama.tags,score:drama.score||"",
  dramaTitle:drama.title,dramaCover:drama.cover,dramaDesc:drama.desc,
  lineName:pr?pr.name:drama.lineName};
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
 var origTitle=textOf(ch.variantTitle)||(sidIt&&sidIt.title?sidIt.title:textOf(ch.title)); // 非默认线路按该种子标题报规格
 var sizeBytes=numOf(ch.sizeBytes)||(sidIt?numOf(sidIt.size):0);
 var adult=!!(ch.adult||(sidIt&&sidIt.adult)||isAdult(origTitle));
 var warn=trafficWarning(sizeBytes);
 var autoSel=!(isRemux(origTitle))&&sizeBytes<HUGE_BYTES; // Remux或>=60GB不自动选
 var backups=Array.isArray(ch.backupUrls)?ch.backupUrls:[];
 var cacheKey="magnetagg-media3:"+hashOf(url)+":"+sizeBytes+":"+(adult?1:0)+":"+backups.length,hit=cacheGet(cacheKey);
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
 // 其余线路从backupUrls磁力dn解析规格，variants列全部可选种子
 var allVariants=[variant],bi;
 for(bi=0;bi<backups.length&&allVariants.length<8;bi++){
  var burl=sanitizeMagnet(textOf(backups[bi]));
  if(burl.indexOf("magnet:")!==0||hashOf(burl)===hashOf(url))continue;
  var dn=/[?&]dn=([^&]+)/.exec(burl),btitle="";
  try{btitle=dn?decodeURIComponent(dn[1]):"";}catch(e){}
  var bsp=specsOf(btitle),bq=qualityOf(btitle),bremux=isRemux(btitle);
  if(bremux)bq={q:bq.q,label:remuxLabel(btitle),w:bq.w};
  allVariants.push({url:burl,referer:"",userAgent:UA,credentials:{userAgent:UA},
   headers:{"User-Agent":UA},quality:bq.q,width:bq.w,height:bq.q,definition:bq.q,
   resolution:bq.label,qualityLabel:bq.label,codec:bsp.codec||"",type:"magnet",
   lineName:lineName,siteId:"magnetagg",backupUrls:[],remux:bremux,
   autoSelect:!bremux,defaultOptimal:false,adult:adult,sizeBytes:0,sizeText:"",
   warning:"",trafficWarning:"",specs:bsp,tags:bsp.tags});}
 var out={url:url,referer:"",userAgent:UA,credentials:variant.credentials,
  headers:variant.headers,quality:quality.q,width:quality.w,height:quality.q,
  definition:quality.q,resolution:quality.label,qualityLabel:quality.label,
  codec:rsp.codec||"",type:"magnet",variants:allVariants,officialTiers:allVariants,specs:rsp,tags:rsp.tags,
  qualityList:allVariants,qualities:allVariants,officialMax:quality.q,
  isOfficialMax:autoSel,autoSelect:autoSel,defaultOptimal:autoSel,remux:remux,adult:adult,
  sizeBytes:sizeBytes,sizeText:fmtSize(sizeBytes),warning:warn,trafficWarning:warn,
  qualitySource:"official",backupUrls:backups};
 cacheSet(cacheKey,{at:Date.now(),data:out},86400000);
 return out;
}
function warmup(){return {ok:true,deviceId:"",installId:""};}
function seasons(){return [];}
module.exports={categories:categories,validCategory:validCategory,catalogPage:catalogPage,
 search:search,suggestions:suggestions,rankingPage:rankingPage,detail:detail,
 resolveMedia:resolveMedia,recommendations:recommendations,
 validRecommendation:validRecommendation,seasons:seasons,warmup:warmup};
