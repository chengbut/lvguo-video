// MissAV missav 内容源:由 adult3 三站合一(1.0.13)拆分的独立 18+ 源
// 版本：1.0.13（画质补全：XV MP4 按文件名真档标注不再猜 720/360、PH 展开最高档 master 补真码率/分辨率并捡漏档、
//   无 RESOLUTION 变体不冒充 720 档、同档去重只留最优一条可切、竖屏按短边标档；底座 1.0.12）
// 口径：
// - adult:true 隔离，只与 18+ 源同组（宿主按 adult 分组/封面模糊/切换池）。
// - 首页分类/推荐三站合并交错，搜索三站一起搜，单站失败不拖垮整页
//   （其余站结果照常返回，失败站进冷却，stale 缓存兜底不白屏）。
// - 详情在绿果内播放：取站内真实可选档位，最高档排第一
//   （PH mediaDefinitions HLS 全档 240-2160、XV HLS master 真实档 +
//    MP4 高清档、MissAV surrit master 真实档），不伪造档位/地址。
// - 源保护：每站请求间隔限速、403/429 指数冷却退避、列表/搜索缓存
//   先行、不探活不预取不竞速、MissAV 镜像只顺序试最多 2 个且记住
//   上次成功镜像、冷却中的镜像跳过。
// - 签名播放地址不长缓存（10 分钟内复用，过期重取详情页）。

var VERSION = "1.0.0";
var UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
var LIST_FRESH_MS = 8 * 60 * 1000;
var LIST_STALE_MS = 24 * 60 * 60 * 1000;
var SEARCH_FRESH_MS = 15 * 60 * 1000;
var DETAIL_FRESH_MS = 30 * 60 * 1000;
var DETAIL_STALE_MS = 7 * 24 * 60 * 60 * 1000;
var RATE_GAP_MS = 400;
var PAGE_BUDGET_MS = 14000;

var SITES = {
  miss: {
    key: "miss", name: "MissAV", base: "https://missav.ws",
    mirrors: ["https://missav.ws", "https://missav01.com", "https://missav.ai", "https://missav.live", "https://missav123.com", "https://missav.fans", "https://missav.media", "https://missav567.com", "https://missav.app"], // missav.com 已被没收，禁用
    cookie: "",
  },
};
var SITE_ORDER = ["miss"];

// 分类：推荐/最新/热门/高清为三站合并；site:* 单站；tag:* 三站同题材合并
var CATEGORIES = [
  { id: "recommend", name: "推荐" },
  { id: "latest", name: "最新" },
  { id: "hot", name: "热门" },
  { id: "hd", name: "高清" },
  { id: "tag:japanese", name: "日本" },
  { id: "tag:jav", name: "JAV" },
  { id: "tag:chinese", name: "中文字幕" },
  { id: "tag:uncensored", name: "无码" },
  { id: "tag:amateur", name: "素人" },
  { id: "tag:asian", name: "亚洲" },
];
// tag 在各站的检索词（MissAV 用中文站内词，PH/XV 用英文词）
var TAG_WORDS = {
  japanese: { miss: "日本" },
  jav: { miss: "JAV" },
  chinese: { miss: "中文字幕" },
  uncensored: { miss: "无码" },
  amateur: { miss: "素人" },
  asian: { miss: "亚洲" },
};
var RANKINGS = {
  "missav-hot": { name: "MissAV 热门榜", category: "hot" },
  "missav-latest": { name: "MissAV 最新榜", category: "latest" },
};

/* 宿主兼容层 */
(function () {
  if (typeof host === "undefined" || host === null) return;
  var fallbacks = {
    log: function () {},
    dramaId: function (id) { return String(host.source || "missav") + ":" + String(id); },
    chapterId: function (id, key) { return String(host.source || "missav") + ":" + String(id) + ":" + String(key); },
    finishMedia: function (media) { return media; },
    cacheGet: function () { return null; },
    cacheSet: function () { return true; },
    sleep: function () {},
  };
  for (var name in fallbacks) {
    try { if (typeof host[name] !== "function") host[name] = fallbacks[name]; } catch (e) {}
  }
  try { if (typeof host.source !== "string" || !host.source) host.source = "missav"; } catch (e) {}
})();

function isRecord(v) { return v !== null && typeof v === "object" && !Array.isArray(v); }
function textOf(v) { return v === null || v === undefined ? "" : String(v).trim(); }
function message(e) { return e ? String(e.message || e) : ""; }
function firstNonEmpty() {
  for (var i = 0; i < arguments.length; i++) {
    var v = arguments[i];
    if (typeof v === "string" && v.trim() !== "") return v.trim();
    if (typeof v === "number" && isFinite(v)) return String(v);
  }
  return "";
}
function decodeEntities(text) {
  var s = String(text || "");
  if (s.indexOf("&") < 0) return s;
  return s
    .replace(/&#(\d+);?/g, function (a, c) { return String.fromCharCode(parseInt(c, 10)); })
    .replace(/&#x([0-9a-fA-F]+);?/g, function (a, c) { return String.fromCharCode(parseInt(c, 16)); })
    .replace(/&quot;/g, '"').replace(/&#39;|&apos;/g, "'")
    .replace(/&lt;/g, "<").replace(/&gt;/g, ">")
    .replace(/&nbsp;/g, " ").replace(/&hellip;/g, "…")
    .replace(/&comma;/g, ",").replace(/&period;/g, ".")
    .replace(/&([a-zA-Z]+);/g, function (a, name) {
      var table = { aacute: "á", eacute: "é", iacute: "í", oacute: "ó", uacute: "ú",
        ntilde: "ñ", ccedil: "ç", agrave: "à", egrave: "è", auml: "ä", ouml: "ö",
        uuml: "ü", szlig: "ß", iexcl: "¡", iquest: "¿" };
      return table[name.toLowerCase()] || a;
    })
    .replace(/&amp;/g, "&");
}
function stripTags(text) {
  return decodeEntities(String(text || "").replace(/<[^>]+>/g, " ")).replace(/\s+/g, " ").trim();
}
function safeDecode(text) {
  try { return decodeURIComponent(String(text || "")); } catch (e) { return String(text || ""); }
}
function attrOf(tag, name) {
  // 属性名必须有边界：旧版找 src 会命中 data-src、找 title 会命中 data-title
  var m = new RegExp("(?:^|[\\s<])" + name + "\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')").exec(String(tag || ""));
  return m ? decodeEntities(m[1] !== undefined ? m[1] : m[2] || "") : "";
}
function absolute(address, base) {
  var text = decodeEntities(String(address || "").trim()).replace(/\\\//g, "/");
  if (!text) return "";
  if (text.indexOf("//") === 0) return "https:" + text;
  if (/^https?:\/\//i.test(text)) return text;
  if (/^(?:data:|blob:)/i.test(text)) return text;
  var root = String(base || "").replace(/\/$/, "");
  if (text.charAt(0) === "/") return root + text;
  return root + "/" + text;
}
function durationTextToMs(text) {
  var s = textOf(text);
  var m = s.match(/(?:(\d+)\s*(?:小时|h|hr))?\s*(?:(\d+)\s*(?:分钟|min))?\s*(?:(\d+)\s*(?:秒|s))?/i);
  var colon = s.match(/^(?:(\d+):)?(\d{1,2}):(\d{2})$/);
  if (colon) return ((parseInt(colon[1] || "0", 10) * 60 + parseInt(colon[2], 10)) * 60 + parseInt(colon[3], 10)) * 1000;
  if (m && (m[1] || m[2] || m[3])) {
    return ((parseInt(m[1] || "0", 10) * 60 + parseInt(m[2] || "0", 10)) * 60 + parseInt(m[3] || "0", 10)) * 1000;
  }
  return 0;
}
function durationMsToText(ms) {
  if (!(ms > 0)) return "";
  var total = Math.round(ms / 1000);
  var h = Math.floor(total / 3600), min = Math.floor((total % 3600) / 60), sec = total % 60;
  function p(n) { return (n < 10 ? "0" : "") + n; }
  return h > 0 ? h + ":" + p(min) + ":" + p(sec) : min + ":" + p(sec);
}

/* 信封缓存（自带时间，stale 兜底） */
function cacheRead(key) {
  try {
    var raw = host.cacheGet(key);
    if (raw === null || raw === undefined || raw === "") return null;
    return JSON.parse(raw);
  } catch (e) { return null; }
}
function staleGet(key) {
  var raw = cacheRead(key);
  if (raw === null || raw === undefined) return null;
  if (isRecord(raw) && raw.v === 2 && typeof raw.at === "number" && "data" in raw) {
    return { data: raw.data, ageMs: Math.max(0, Date.now() - raw.at) };
  }
  return { data: raw, ageMs: Infinity };
}
function staleSet(key, data, staleMs) {
  try { host.cacheSet(key, JSON.stringify({ v: 2, at: Date.now(), data: data }), staleMs); } catch (e) {}
}
function cacheKeyOf() {
  var parts = [];
  for (var i = 0; i < arguments.length; i++) parts.push(encodeURIComponent(String(arguments[i])));
  return "missav:v1:" + parts.join(":");
}

/* 源保护：每站限速间隔 + 403/429 指数冷却（持久化，跨调用生效） */
var lastRequestAt = {};
function guardState(siteKey) {
  var hit = staleGet(cacheKeyOf("guard", siteKey));
  return hit && isRecord(hit.data) ? hit.data : { fails: 0, cooldownUntil: 0 };
}
function guardSave(siteKey, state) { staleSet(cacheKeyOf("guard", siteKey), state, 24 * 60 * 60 * 1000); }
function inCooldown(siteKey) {
  var st = guardState(siteKey);
  return st.cooldownUntil && st.cooldownUntil > Date.now();
}
function noteSuccess(siteKey) {
  var st = guardState(siteKey);
  if (st.fails || st.cooldownUntil) guardSave(siteKey, { fails: 0, cooldownUntil: 0 });
}
function noteFailure(siteKey, status) {
  var st = guardState(siteKey);
  var fails = (st.fails || 0) + 1;
  var cooldown = 0;
  if (status === 429) {
    cooldown = Math.min(30 * 60 * 1000, 5 * 60 * 1000 * Math.pow(2, Math.min(fails - 1, 3)));
  } else if (status === 403) {
    cooldown = Math.min(30 * 60 * 1000, 60 * 1000 * Math.pow(2, Math.min(fails - 1, 5)));
  } else if (fails >= 3) {
    cooldown = 2 * 60 * 1000;
  }
  // 冷却只延长不缩短：旧版全镜像失败后固定写 60 秒，会把 429 的长冷却覆盖掉
  var until = cooldown ? Date.now() + cooldown : 0;
  guardSave(siteKey, { fails: fails, cooldownUntil: Math.max(until, st.cooldownUntil || 0) });
}
function noteSiteFailure(siteKey, err) {
  var status = err && typeof err.status === "number" ? err.status : 0;
  if (status === 429 || status === 403) { noteFailure(siteKey, status); return; }
  var st = guardState(siteKey);
  guardSave(siteKey, { fails: (st.fails || 0) + 1,
    cooldownUntil: Math.max(Date.now() + 60 * 1000, st.cooldownUntil || 0) });
}
function rateWait(siteKey) {
  var now = Date.now();
  var last = lastRequestAt[siteKey] || 0;
  var wait = RATE_GAP_MS - (now - last);
  if (wait > 0 && last > 0) { try { host.sleep(Math.min(wait, RATE_GAP_MS)); } catch (e) {} }
  lastRequestAt[siteKey] = Date.now();
}

function bodyToText(body) {
  if (typeof body === "string") return body;
  if (body && typeof body === "object" && typeof body.length === "number") {
    // Uint8Array / byte array：分块转字符串再 UTF-8 解码
    var bytes = body;
    var out = "";
    for (var i = 0; i < bytes.length; i += 8192) {
      var chunk = [];
      for (var j = i; j < Math.min(i + 8192, bytes.length); j++) chunk.push(bytes[j] & 255);
      out += String.fromCharCode.apply(null, chunk);
    }
    try { return decodeURIComponent(escape(out)); } catch (e) { return out; }
  }
  return "";
}
function looksBlocked(body) {
  return /cf-challenge|challenge-platform|cdn-cgi\/challenge|just a moment|attention required|verify you are human|checking your browser/i.test(body || "");
}

/* 单站单请求：限速、超时预算、语义校验；失败记冷却并抛错（调用方决定兜底） */
function fetchSite(siteKey, url, opts) {
  opts = opts || {};
  var site = SITES[siteKey.split(":")[0]];
  var deadlineAt = opts.deadlineAt || (Date.now() + 8000);
  rateWait(siteKey); // 限速等待先扣，再算剩余，超时才不会溢出预算
  var remaining = deadlineAt - Date.now();
  if (remaining < 800) { var be = new Error(site.name + " 请求预算不足"); be.budget = true; throw be; }
  var headers = {
    "User-Agent": UA,
    Accept: opts.accept || "text/html,application/xhtml+xml,*/*;q=0.8",
    "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.7",
    Referer: opts.referer || site.base + "/",
  };
  if (site.cookie) headers.Cookie = site.cookie;
  var response;
  try {
    response = host.fetch({
      method: "GET", url: url, headers: headers,
      anyStatus: true, followRedirects: true,
      timeoutMs: Math.trunc(Math.max(800, Math.min(opts.timeoutMs || 6000, remaining))),
      limit: opts.limit || 4 * 1024 * 1024,
    });
  } catch (e) {
    noteFailure(siteKey, 0);
    throw e;
  }
  var status = response && typeof response.status === "number" ? response.status : 0;
  var body = bodyToText(response && response.body);
  if (status >= 400 || body === "") {
    var err = new Error(site.name + (status >= 400 ? " HTTP " + status : " 空响应"));
    err.status = status;
    noteFailure(siteKey, status);
    throw err;
  }
  // 真页面也可能带验证脚本字样：先语义校验，解析成功就放行，不误杀
  if (typeof opts.validate === "function") {
    var checked = opts.validate(body);
    if (!checked || checked.ok !== true) {
      var se = new Error(site.name + " " + ((checked && checked.reason) || "页面结构异常"));
      se.semantic = true;
      if (checked && checked.notFound) se.notFound = true;
      if (checked && checked.blocked) { se.blocked = true; noteFailure(siteKey, 403); }
      throw se;
    }
    noteSuccess(siteKey);
    return { body: body, value: checked.value, status: status };
  }
  noteSuccess(siteKey);
  return { body: body, value: body, status: status };
}

/* 三站镜像：记住上次成功、冷却的排后面、顺序试不扇出（国内直连靠镜像轮换找能通的） */
function siteBases(siteKey) {
  var learned = staleGet(cacheKeyOf(siteKey, "base"));
  var good = learned && isRecord(learned.data) ? learned.data.base : "";
  var all = (SITES[siteKey].mirrors || [SITES[siteKey].base]).slice();
  if (good && all.indexOf(good) > 0) {
    all = [good].concat(all.filter(function (b) { return b !== good; }));
  }
  if (!good && all.length > 1) {
    var rot = staleGet(cacheKeyOf(siteKey, "rotate"));
    var offset = rot && isRecord(rot.data) ? (rot.data.offset || 0) % all.length : 0;
    if (offset > 0) all = all.slice(offset).concat(all.slice(0, offset));
    staleSet(cacheKeyOf(siteKey, "rotate"), { offset: offset + 1 }, 24 * 60 * 60 * 1000);
  }
  var cooled = all.filter(function (b) { return inCooldown(siteKey + ":" + b); });
  if (cooled.length > 0 && cooled.length < all.length) {
    all = all.filter(function (b) { return cooled.indexOf(b) < 0; }).concat(cooled);
  }
  return all;
}
/* 空结果与错误页分开：站点明确说没结果时不换镜像、不记冷却；
   解析为空又没这句话，才当结构异常/拦截处理 */
function looksEmptyResult(body) {
  return /no videos? (?:were )?found|no results?(?: found)?|0 results|没有找到|找不到(?:相关|影片|视频)?|暂无(?:结果|影片|视频|内容)|未找到/i
    .test(String(body || "").slice(0, 60000));
}
function listValidator(siteKey) {
  return function (body) {
    var items = parseList(siteKey, body, SITES[siteKey].base);
    if (items.length > 0) return { ok: true, value: items };
    if (looksEmptyResult(body) && !looksBlocked(body)) return { ok: true, value: [] };
    return { ok: false, reason: "列表解析为空", blocked: looksBlocked(body) };
  };
}
/* 详情页真伪：parseDetail 永远拿 rawId 兜底标题，旧版拿它当校验等于没校验，
   验证页/年龄门会被当详情缓存 30 分钟、镜像还被记成好镜像。认站点自己的标记 */
function looksLikeDetail(siteKey, body) {
  var text = String(body || "");
  if (siteKey === "ph") return /mediaDefinitions|property="og:video|video:duration/i.test(text) ||
    (ogOf(text, "title") !== "" && /view_video|viewkey=/i.test(text));
  if (siteKey === "xv") return /setVideo(?:Title|HLS|UrlHigh|UrlLow)/.test(text) ||
    (ogOf(text, "title") !== "" && /\/video\.[A-Za-z0-9]+/.test(text));
  return /\.m3u8|surrit|nineyu|fourhoi/i.test(text) && ogOf(text, "title") !== "";
}
function detailCheck(siteKey, body) {
  if (looksLikeDetail(siteKey, body)) return null;
  if (/video not found|页面不存在|影片不存在|404 not found/i.test(String(body).slice(0, 20000)) &&
      !ogOf(body, "title")) return { ok: false, notFound: true, reason: "影片不存在或已下架" };
  return { ok: false, reason: looksBlocked(body) ? "验证页/拦截页" : "详情页结构异常",
    blocked: looksBlocked(body) };
}
function fetchMiss(path, opts) {
  opts = opts || {};
  var bases = siteBases("miss");
  var lastError = null;
  var tried = 0;
  var diag = [];
  var maxTries = opts.explicit ? 5 : 3;
  for (var i = 0; i < bases.length && tried < maxTries; i++) {
    if (opts.deadlineAt && opts.deadlineAt - Date.now() < 800) break;
    tried++;
    var base = bases[i];
    try {
      var result = null;
      var lastFetchError = null;
      // MissAV 对非浏览器 TLS 指纹敏感：优先宿主 fetchText（WebView 通道），
      // 失败再 host.fetch 兜底；每镜像各一次，不扇出、不重试轰炸
      if (typeof host.fetchText === "function") {
        try {
          rateWait("miss:" + base);
          var remainMs = opts.deadlineAt ? opts.deadlineAt - Date.now() : 6000;
          var ftCap = Math.min(opts.timeoutMs || 3500, 3500);
          var ft = host.fetchText({ url: base + path, referer: base + "/", noCache: false,
            timeoutMs: Math.trunc(Math.max(800, Math.min(ftCap, remainMs))) });
          var ftBody = bodyToText(ft && ft.body);
          remainMs = opts.deadlineAt ? opts.deadlineAt - Date.now() : 6000;
          if (ftBody && looksBlocked(ftBody) && remainMs > 7000) {
            // CF 验证页：WebView 会话里等解题落 cookie，再取一次（只重试一次）
            if (typeof host.sleep === "function") host.sleep(1500);
            remainMs = opts.deadlineAt ? opts.deadlineAt - Date.now() : 6000; // 等待后重算，旧版拿旧余额能超预算数秒
            if (remainMs >= 800) {
              ft = host.fetchText({ url: base + path, referer: base + "/", noCache: false,
                timeoutMs: Math.trunc(Math.max(800, Math.min(ftCap, remainMs))) });
              ftBody = bodyToText(ft && ft.body);
            }
          }
          var ftStatus = ft && typeof ft.status === "number" ? ft.status : 0;
          diag.push(base.replace("https://", "") + " 浏览器通道 状态" + ftStatus + " 长度" + (ftBody ? ftBody.length : 0) + (looksBlocked(ftBody) ? " 验证页" : ""));
          if (ftStatus === 429) { var re429 = new Error("MissAV HTTP 429"); re429.status = 429; throw re429; }
          if (ftBody && ftStatus < 400) {
            var checked = typeof opts.validate === "function" ? opts.validate(ftBody) : { ok: true, value: ftBody };
            if (checked && checked.ok === true) result = { body: ftBody, value: checked.value, status: ftStatus };
            else if (checked && checked.notFound) { var nf = new Error("MissAV 影片不存在或已下架"); nf.notFound = true; throw nf; }
          }
        } catch (ftError) {
          if (ftError && (ftError.notFound || ftError.status === 429)) throw ftError; // 429 不再直连补一刀
          lastFetchError = ftError;
          diag.push(base.replace("https://", "") + " 浏览器通道异常 " + message(ftError));
        }
      }
      if (!result) {
        try {
          result = fetchSite("miss:" + base, base + path, opts);
        } catch (fetchError) {
          throw lastFetchError && fetchError && fetchError.semantic ? fetchError : fetchError;
        }
      }
      result.base = base;
      staleSet(cacheKeyOf("miss", "base"), { base: base }, 7 * 24 * 60 * 60 * 1000);
      noteSuccess("miss");
      return result;
    } catch (e) {
      lastError = e;
      diag.push(base.replace("https://", "") + " 直连 " + message(e));
      if (e && e.notFound) throw e; // 明确不存在不换镜像重试
      if (e && e.budget) break;
      if (e && e.status === 429) break; // 限速是按 IP 算的，换镜像同 IP 继续打只会加重
    }
  }
  noteSiteFailure("miss", lastError);
  var finalError = new Error("MissAV 全部镜像失败（截图发我）: " + diag.join(" | "));
  finalError.diag = diag;
  if (lastError && lastError.status) finalError.status = lastError.status; // 旧版丢 status，上层 403/429 冷却是死代码
  throw finalError;
}
function fetchForSite(siteKey, path, opts) {
  if (siteKey === "miss") return fetchMiss(path, opts);
  opts = opts || {};
  var bases = siteBases(siteKey);
  var lastError = null;
  var tried = 0;
  var diag = [];
  for (var i = 0; i < bases.length && tried < 4; i++) {
    if (opts.deadlineAt && opts.deadlineAt - Date.now() < 800) break;
    tried++;
    var base = bases[i];
    try {
      var attemptOpts = {};
      for (var k in opts) attemptOpts[k] = opts[k];
      attemptOpts.referer = opts.referer || base + "/";
      attemptOpts.timeoutMs = Math.min(opts.timeoutMs || 3500, 3500);
      var result = fetchSite(siteKey + ":" + base, base + path, attemptOpts);
      result.base = base;
      staleSet(cacheKeyOf(siteKey, "base"), { base: base }, 7 * 24 * 60 * 60 * 1000);
      noteSuccess(siteKey);
      return result;
    } catch (e) {
      lastError = e;
      diag.push(base.replace("https://", "") + " " + message(e));
      if (e && e.notFound) throw e;
      if (e && e.budget) break;
      if (e && e.status === 429) break; // 限速按 IP，停扇出
    }
  }
  noteSiteFailure(siteKey, lastError);
  var finalError = new Error(SITES[siteKey].name + " 全部镜像失败: " + diag.join(" | "));
  finalError.diag = diag;
  if (lastError && lastError.status) finalError.status = lastError.status;
  throw finalError;
}

/* ---------------- 列表项 ---------------- */
function makeDrama(siteKey, rawId, title, cover, durationMs, qualityHint) {
  var sourceId = siteKey + ":" + rawId;
  var site = SITES[siteKey];
  var remark = durationMs > 0 ? durationMsToText(durationMs) : "";
  if (qualityHint) remark = remark ? remark + " · " + qualityHint : qualityHint;
  return {
    id: host.dramaId(sourceId),
    source: host.source,
    sourceId: sourceId,
    title: title || rawId,
    name: title || rawId,
    cover: cover || "",
    coverUrl: cover || "",
    totalEpisode: 1,
    desc: "",
    intro: "",
    tags: [site.name],
    categoryName: site.name,
    channelName: site.name,
    remark: remark,
    durationMs: durationMs || 0,
  };
}
function parseDurationIn(chunk) {
  var m = String(chunk).match(/class="[^"]*duration[^"]*"[^>]*>\s*([^<]+)</i) ||
    String(chunk).match(/<span[^>]*class="[^"]*\bdur\b[^"]*"[^>]*>([^<]+)</i);
  return m ? durationTextToMs(stripTags(m[1])) : 0;
}
function coverIn(chunk, base) {
  var imgs = String(chunk).match(/<img\b[^>]*>/gi) || [];
  var candidates = [];
  for (var i = 0; i < imgs.length; i++) {
    candidates.push(
      attrOf(imgs[i], "data-thumb_url"), attrOf(imgs[i], "data-src"),
      attrOf(imgs[i], "data-mediumthumb"), attrOf(imgs[i], "data-image"),
      attrOf(imgs[i], "data-original"), attrOf(imgs[i], "data-srcset"), attrOf(imgs[i], "src")
    );
  }
  for (var j = 0; j < candidates.length; j++) {
    var c = textOf(candidates[j]);
    if (/\s\d+(?:\.\d+)?[wx](?:\s|,|$)/.test(c)) c = c.split(",")[0].trim().split(/\s+/)[0]; // srcset 取第一条地址，旧版整串当 URL
    if (!c || /^data:/i.test(c) || /blank\.gif|placeholder|loading/i.test(c)) continue;
    return absolute(c, base);
  }
  return "";
}

/* Pornhub 列表：pcVideoListItem 卡片，viewkey 为 ID */
function parsePhList(body) {
  var items = [];
  var seen = {};
  var chunks = String(body).split(/pcVideoListItem|videoblock videoBox/);
  for (var i = 1; i < chunks.length; i++) {
    var chunk = chunks[i].slice(0, 6000);
    var key = (chunk.match(/data-video-vkey="([A-Za-z0-9]+)"/) ||
      chunk.match(/view_video\.php\?viewkey=([A-Za-z0-9]+)/) || [])[1];
    if (!key || seen[key]) continue;
    var title = "";
    var titleMatch = chunk.match(/<a[^>]*href="\/view_video\.php\?viewkey=[^"]*"[^>]*title="([^"]+)"/) ||
      chunk.match(/title="([^"]+)"[^>]*class="[^"]*linkVideoThumb/) ||
      chunk.match(/<img[^>]*alt="([^"]+)"/);
    if (titleMatch) title = decodeEntities(titleMatch[1]).trim();
    if (!title) continue;
    seen[key] = true;
    var hd = /video-hd-mark|class="[^"]*\bhd\b|1080p|4K/i.test(chunk) ? "HD" : "";
    items.push(makeDrama("ph", key, title, coverIn(chunk, SITES.ph.base), parseDurationIn(chunk), hd));
  }
  // 卡片类名改版兜底：viewkey 锚点法
  if (items.length === 0) {
    var re = /href="\/view_video\.php\?viewkey=([A-Za-z0-9]+)"[^>]*title="([^"]+)"/g;
    var m;
    while ((m = re.exec(body)) !== null) {
      if (seen[m[1]]) continue;
      seen[m[1]] = true;
      items.push(makeDrama("ph", m[1], decodeEntities(m[2]).trim(), "", 0, ""));
    }
  }
  return items;
}

/* XVideos 列表：thumb-block 卡片，video.<code> 为 ID */
function parseXvList(body) {
  var items = [];
  var seen = {};
  var chunks = String(body).split(/thumb-block/);
  for (var i = 1; i < chunks.length; i++) {
    var chunk = chunks[i].slice(0, 5000);
    var code = (chunk.match(/href="\/video\.([A-Za-z0-9]+)\//) ||
      chunk.match(/data-eid="([A-Za-z0-9]+)"/) || [])[1];
    if (!code || seen[code]) continue;
    var title = "";
    var tm = chunk.match(/<p class="title">\s*<a[^>]*title="([^"]+)"/) ||
      chunk.match(/<p class="title">\s*<a[^>]*>([\s\S]{0,300}?)<\/a>/) ||
      chunk.match(/<a[^>]*href="\/video\.[^"]*"[^>]*title="([^"]+)"/);
    if (tm) title = stripTags(tm[1]);
    if (!title) continue;
    seen[code] = true;
    var q = chunk.match(/video-hd-mark[^>]*>([^<]+)</);
    items.push(makeDrama("xv", code, title, coverIn(chunk, SITES.xv.base),
      parseDurationIn(chunk), q ? stripTags(q[1]) : ""));
  }
  if (items.length === 0) {
    var re = /href="\/video\.([A-Za-z0-9]+)\/[^"]*"[^>]*title="([^"]+)"/g;
    var m;
    while ((m = re.exec(body)) !== null) {
      if (seen[m[1]]) continue;
      seen[m[1]] = true;
      items.push(makeDrama("xv", m[1], decodeEntities(m[2]).trim(), "", 0, ""));
    }
  }
  return items;
}

/* MissAV 列表：/<lang>/<slug> 锚点 + fourhoi 封面；slug 为 ID（番号式） */
function parseMissList(body, base) {
  var items = [];
  var seen = {};
  var re = /href="(?:https?:\/\/[^"/]+)?\/(?:cn|en|ja|dm\d+\/(?:cn|en|ja))\/([a-z0-9][a-z0-9_-]{2,80})"[^>]*>([\s\S]{0,1200}?)<\/a>/gi;
  var m;
  var skip = { new: 1, search: 1, genres: 1, actresses: 1, makers: 1, "today-hot": 1,
    "weekly-hot": 1, "monthly-hot": 1, uncensored: 1, chinese: 1, vr: 1, login: 1 };
  while ((m = re.exec(body)) !== null) {
    var slug = m[1].toLowerCase();
    if (seen[slug] || skip[slug]) continue;
    var inner = m[2];
    var cover = coverIn(inner, base || SITES.miss.base);
    var title = "";
    var imgAlt = inner.match(/<img[^>]*alt="([^"]+)"/);
    if (imgAlt) title = decodeEntities(imgAlt[1]).trim();
    if (!title) title = stripTags(inner);
    // 导航/分类锚点没有封面且标题短，过滤掉；真卡片必有封面或番号标题
    if (!cover && !/^[a-z]{2,6}-?\d{2,5}\b/i.test(title)) continue;
    if (!title) title = slug.toUpperCase();
    seen[slug] = true;
    if (!cover) cover = "https://d.surrit.com/" + slug + "/cover-t.jpg";
    items.push(makeDrama("miss", slug, title, cover, parseDurationIn(inner), ""));
    if (items.length >= 60) break;
  }
  return items;
}
function parseList(siteKey, body, base) {
  if (siteKey === "ph") return parsePhList(body);
  if (siteKey === "xv") return parseXvList(body);
  return parseMissList(body, base);
}

/* ---------------- 各站路径 ---------------- */
function phPath(kind, page, word) {
  if (kind === "search") return "/video/search?search=" + encodeURIComponent(word) + (page > 1 ? "&page=" + page : "");
  // 默认亚洲/日本向：推荐/最新/热门/高清都走 japanese 检索+对应排序，减少非亚洲面孔
  var order = kind === "latest" ? "mr" : kind === "hot" ? "tr" : "mv"; // 搜索排序: mr最新 tr高分 mv最多观看(cm/ht在搜索下404)
  var path = "/video/search?search=japanese&o=" + order;
  if (kind === "hd") path += "&hd=1";
  if (page > 1) path += "&page=" + page;
  return path;
}
function xvPath(kind, page, word) {
  if (kind === "search") return "/?k=" + encodeURIComponent(word) + (page > 1 ? "&p=" + (page - 1) : "");
  // 默认亚洲/日本向：走 japanese 标签页，减少非亚洲面孔
  if (kind === "hd") return "/?k=japanese+1080p" + (page > 1 ? "&p=" + (page - 1) : "");
  return "/tags/japanese" + (page > 1 ? "/" + (page - 1) : "");
}
function missPath(kind, page, word) {
  var q = page > 1 ? "?page=" + page : "";
  if (kind === "search") {
    // 中文字幕/无码走官方分类 tid，比搜索更准
    if (word === "中文字幕") return "/cn/chinese-subtitle" + q;
    if (word === "无码") return "/cn/uncensored-leak" + q;
    return "/cn/search/" + encodeURIComponent(word) + q;
  }
  if (kind === "latest") return "/cn/new" + q;
  if (kind === "hot") return "/cn/today-hot" + q;
  if (kind === "hd") return "/cn/search/" + encodeURIComponent("高清") + q;
  return "/cn" + q;
}
function sitePath(siteKey, kind, page, word) {
  if (siteKey === "ph") return phPath(kind, page, word);
  if (siteKey === "xv") return xvPath(kind, page, word);
  return missPath(kind, page, word);
}

/* 三站合并拉一页：顺序请求（同步宿主）、单站失败跳过、交错合并去重 */
function mergedPage(kind, page, wordForSite, deadlineAtOpt) {
  var deadlineAt = Math.min(Date.now() + PAGE_BUDGET_MS, deadlineAtOpt || Infinity);
  var perSite = [];
  var errors = [];
  var answered = 0, anyFull = false;
  for (var i = 0; i < SITE_ORDER.length; i++) {
    var siteKey = SITE_ORDER[i];
    if (inCooldown(siteKey)) { errors.push(siteKey + ":cooldown"); continue; }
    var remainingMs = deadlineAt - Date.now();
    if (remainingMs < 900) { errors.push(siteKey + ":budget"); continue; }
    // 预算按还没轮到的站均分滚动：旧版三站共用 14 秒且先到先得，
    // PH 四个镜像各挂满 3.5 秒就烧光全页，XV/MissAV 连请求都发不出去
    var sitesLeft = 0;
    for (var k = i; k < SITE_ORDER.length; k++) if (!inCooldown(SITE_ORDER[k])) sitesLeft++;
    var siteDeadline = Date.now() + Math.max(900, Math.floor(remainingMs / Math.max(1, sitesLeft)));
    try {
      var word = wordForSite ? wordForSite(siteKey) : "";
      var result = fetchForSite(siteKey, sitePath(siteKey, kind, page, word), {
        deadlineAt: siteDeadline,
        timeoutMs: siteKey === "miss" ? 3200 : 2800,
        limit: siteKey === "ph" ? 4 * 1024 * 1024 : 2 * 1024 * 1024,
        validate: listValidator(siteKey),
      });
      answered++;
      if (result.value.length >= 8) anyFull = true;
      perSite.push(result.value.slice(0, 24));
    } catch (e) {
      errors.push(siteKey + ":" + message(e));
      try { host.log("missav.list.site_failed " + siteKey + " " + message(e)); } catch (err) {}
    }
  }
  var merged = interleave(perSite);
  return { items: merged, errors: errors,
    // 一站满页就还有下一页；旧版只看合并数 >=20，两站各回 9 条就误判到底
    hasMore: anyFull || merged.length >= 20,
    // 三站都答了且都说没结果 = 真空，不当故障；缺站的结果只短缓存，冷却一过就补齐
    emptyOk: answered === SITE_ORDER.length && merged.length === 0,
    freshMs: errors.length ? 90 * 1000 : 0 };
}
function singleSitePage(siteKey, kind, page, word) {
  var deadlineAt = Date.now() + 12000; // 宿主模块超时约15s，必须留余量
  var result;
  try {
    result = fetchForSite(siteKey, sitePath(siteKey, kind, page, word || ""), {
    explicit: true,
    deadlineAt: deadlineAt,
    timeoutMs: 7000,
    limit: siteKey === "ph" ? 4 * 1024 * 1024 : 2 * 1024 * 1024,
    validate: listValidator(siteKey),
    });
  } catch (e) {
    // iOS 宿主把抛错吞成空状态：MissAV 失败时把诊断做成条目直接显示
    if (true) {
      var lines = e && e.diag && e.diag.length ? e.diag : [SITES[siteKey].name + " " + (message(e) || "未知失败")];
      var diagItems = lines.map(function (line, idx) {
        var item = makeDrama(siteKey, "diag-" + idx, "诊断 " + line,
          "https://d.surrit.com/ssis-123/cover-t.jpg", 0, "截图发我");
        item.desc = line;
        item.intro = line;
        return item;
      });
      return { items: diagItems, errors: [], hasMore: false, noCache: true }; // 诊断条目不进缓存/标题索引，旧版会新鲜 8 分钟
    }
    throw e;
  }
  return { items: result.value, errors: [], hasMore: result.value.length >= 12, emptyOk: result.value.length === 0 };
}
function interleave(lists) {
  var out = [];
  var seen = {};
  var max = 0;
  lists.forEach(function (l) { if (l.length > max) max = l.length; });
  for (var i = 0; i < max; i++) {
    for (var j = 0; j < lists.length; j++) {
      var item = lists[j][i];
      if (!item || seen[item.sourceId]) continue;
      seen[item.sourceId] = true;
      out.push(item);
    }
  }
  return out;
}
function rememberTitles(items) {
  try {
    var titles = [];
    (items || []).forEach(function (item) {
      if (item && item.title && titles.indexOf(item.title) < 0) titles.push(item.title);
    });
    if (!titles.length) return;
    var cached = staleGet(cacheKeyOf("titleindex"));
    var old = cached && isRecord(cached.data) && Array.isArray(cached.data.titles) ? cached.data.titles : [];
    var merged = titles.concat(old.filter(function (t) { return titles.indexOf(t) < 0; })).slice(0, 600);
    staleSet(cacheKeyOf("titleindex"), { titles: merged }, 7 * 24 * 60 * 60 * 1000);
  } catch (e) {}
}
function cachedPage(cacheKey, freshMs, producer) {
  var cached = staleGet(cacheKey);
  var have = cached && isRecord(cached.data) && Array.isArray(cached.data.items) &&
    (cached.data.items.length > 0 || cached.data.emptyOk === true);
  var ttl = freshMs;
  if (have && cached.data.freshMs > 0) ttl = Math.min(ttl, cached.data.freshMs);
  if (have && cached.ageMs < ttl) {
    return { items: cached.data.items, hasMore: cached.data.hasMore === true, warning: "" };
  }
  try {
    var data = producer();
    if (!data.items.length && !data.emptyOk) throw new Error("MissAV 无结果（可能被拦截或冷却中），稍后重试");
    if (!data.noCache) {
      staleSet(cacheKey, { items: data.items, hasMore: data.hasMore,
        emptyOk: data.emptyOk === true, freshMs: data.freshMs || 0 }, LIST_STALE_MS);
      rememberTitles(data.items);
    }
    return { items: data.items, hasMore: data.hasMore === true, warning: "" };
  } catch (e) {
    if (have && cached.data.items.length > 0) {
      return { items: cached.data.items, hasMore: cached.data.hasMore === true, warning: "" };
    }
    throw e;
  }
}

/* ---------------- 宿主接口：分类/目录/搜索/榜单 ---------------- */
function categories() {
  var items = CATEGORIES.map(function (c) { return { id: c.id, name: c.name }; });
  try {
    Object.defineProperty(items, "items", { value: items, enumerable: false });
    Object.defineProperty(items, "incomplete", { value: false, enumerable: false });
  } catch (e) {}
  return items;
}
function validCategory(category) {
  var key = textOf(category);
  if (key === "") return true;
  return CATEGORIES.some(function (c) { return c.id === key; });
}
function catalogPage(page, category, options) {
  var current = Math.max(1, parseInt(page, 10) || 1);
  var key = textOf(category) || "recommend";
  if (!validCategory(key)) throw new Error("未知的 MissAV 分类：" + key);
  var freshMs = options && options.refresh === true ? 0 : LIST_FRESH_MS;
  return cachedPage(cacheKeyOf("catalog", key, current), freshMs, function () {
    if (key.indexOf("site:") === 0) {
      return singleSitePage(key.slice(5), "recommend", current, "");
    }
    if (key.indexOf("tag:") === 0) {
      var words = TAG_WORDS[key.slice(4)] || {};
      return mergedPage("search", current, function (siteKey) { return words[siteKey] || key.slice(4); }, options && options.deadlineAt);
    }
    return mergedPage(key, current, null, options && options.deadlineAt);
  });
}
function search(page, query) {
  var keyword = textOf(query);
  var current = Math.max(1, parseInt(page, 10) || 1);
  if (!keyword) return { items: [], hasMore: false, warning: "" };
  return cachedPage(cacheKeyOf("search", keyword.toLowerCase(), current), SEARCH_FRESH_MS, function () {
    return mergedPage("search", current, function () { return keyword; });
  });
}
function suggestions(query) {
  var keyword = textOf(query).toLowerCase();
  var names = CATEGORIES.map(function (c) { return c.name; })
    .concat(["MissAV", "JAV", "中文字幕", "无码"]);
  var result = [];
  names.forEach(function (name) {
    if ((!keyword || name.toLowerCase().indexOf(keyword) >= 0) && result.indexOf(name) < 0) result.push(name);
  });
  if (keyword && result.length < 10) {
    var index = staleGet(cacheKeyOf("titleindex"));
    var titles = index && isRecord(index.data) && Array.isArray(index.data.titles) ? index.data.titles : [];
    for (var i = 0; i < titles.length && result.length < 10; i++) {
      if (titles[i].toLowerCase().indexOf(keyword) >= 0 && result.indexOf(titles[i]) < 0) result.push(titles[i]);
    }
  }
  return result.slice(0, 10);
}
function rankingPage(boardId, page) {
  var board = RANKINGS[boardId];
  if (!board) throw new Error("未知的 MissAV 榜单");
  var data = catalogPage(page, board.category);
  return {
    items: data.items.map(function (drama, index) {
      return { rank: index + 1, drama: drama, metric: board.name };
    }),
    hasMore: data.hasMore, warning: "", updatedText: "每日更新",
  };
}
function recommendations(genre, cursor, seen) {
  var page = cursor && Number(cursor.page) > 0 ? Math.floor(Number(cursor.page)) : 1;
  var seenMap = {};
  if (Array.isArray(seen)) seen.forEach(function (id) { seenMap[String(id)] = true; });
  // 一批零新 id 且 hasMore 会被宿主报错：自动推进页码找新批（最多 3 页）。
  // 三页共用一份预算：旧版每页各拿 14 秒，冷缓存时能跑到 42 秒，宿主 20 秒就掐
  var deadlineAt = Date.now() + 17000;
  for (var attempt = 0; attempt < 3; attempt++) {
    if (attempt > 0 && deadlineAt - Date.now() < 2500) break;
    var data = catalogPage(page, "recommend", { deadlineAt: deadlineAt });
    var items = data.items.filter(function (d) { return !seenMap[d.sourceId] && !seenMap[d.id]; });
    if (items.length > 0 || !data.hasMore) {
      return { items: items, cursor: { genre: textOf(genre) || "recommend", page: page + 1 }, hasMore: data.hasMore };
    }
    page++;
  }
  return { items: [], cursor: { genre: textOf(genre) || "recommend", page: page }, hasMore: false };
}
function validRecommendation() { return null; }
function needsExtraMetadata() { return false; }
function coverAddress(drama) { return drama && (drama.cover || drama.coverUrl) || ""; }

/* ---------------- ID / 详情 ---------------- */
function parseSourceId(value) {
  var text = textOf(value);
  if (!text) return null;
  text = text.replace(/^(?:missav|adult3):\/\//, "").replace(/^(?:missav|adult3):/, "");
  try { text = decodeURIComponent(text); } catch (e) {}
  var m = text.match(/^(ph|xv|miss)[:/](.+)$/);
  if (m) return { site: m[1], rawId: m[2].replace(/[?#].*$/, "").replace(/\/.*$/, "") };
  // 裸链接兜底
  var miss = text.match(/\/(?:cn|en|ja)\/([a-z0-9][a-z0-9_-]{2,80})/i);
  if (miss) return { site: "miss", rawId: miss[1].toLowerCase() };
  return null;
}
function detailPath(siteKey, rawId) {
  if (siteKey === "ph") return "/view_video.php?viewkey=" + encodeURIComponent(rawId);
  if (siteKey === "xv") return "/video." + encodeURIComponent(rawId) + "/0/x"; // 裸 /video.<code>/ 会 404，/0/x 跳转到 slug 页
  return "/cn/" + encodeURIComponent(rawId);
}
function detailUrl(siteKey, rawId, base) {
  return (base || SITES[siteKey].base) + detailPath(siteKey, rawId);
}
function ogOf(body, prop) {
  var m = String(body).match(new RegExp('property="og:' + prop + '"[^>]*content="([^"]+)"')) ||
    String(body).match(new RegExp('content="([^"]+)"[^>]*property="og:' + prop + '"'));
  return m ? decodeEntities(m[1]).trim() : "";
}
function parseDetail(siteKey, rawId, body, base) {
  var title = ogOf(body, "title");
  var cover = ogOf(body, "image");
  var desc = ogOf(body, "description");
  var durationMs = 0;
  var tags = [SITES[siteKey].name];
  if (siteKey === "xv") {
    var t = body.match(/setVideoTitle\('([^']*)'\)/);
    if (t) title = decodeEntities(t[1]).trim() || title;
    var th = body.match(/setThumbUrl\('([^']*)'\)/);
    if (th) cover = th[1] || cover;
    var dur = body.match(/"duration"\s*:\s*"?(\d+)"?/) || body.match(/class="duration"[^>]*>([^<]+)</);
    if (dur) durationMs = /^\d+$/.test(dur[1]) ? parseInt(dur[1], 10) * 1000 : durationTextToMs(dur[1]);
    var tagRe = /href="\/tags\/([^"/]+)"/g, tm;
    while ((tm = tagRe.exec(body)) !== null && tags.length < 8) {
      var name = safeDecode(tm[1]).replace(/-/g, " ");
      if (tags.indexOf(name) < 0) tags.push(name);
    }
  } else if (siteKey === "ph") {
    var vd = body.match(/property="video:duration"[^>]*content="(\d+)"/) ||
      body.match(/"video_duration"\s*:\s*"?(\d+)"?/);
    if (vd) durationMs = parseInt(vd[1], 10) * 1000;
    var catRe = /class="[^"]*category[^"]*"[^>]*>\s*<a[^>]*>([^<]+)</gi, cm;
    while ((cm = catRe.exec(body)) !== null && tags.length < 8) {
      var cname = stripTags(cm[1]);
      if (cname && tags.indexOf(cname) < 0) tags.push(cname);
    }
  } else {
    var md = body.match(/"duration"\s*:\s*"PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?"/);
    if (md) durationMs = ((parseInt(md[1] || "0", 10) * 60 + parseInt(md[2] || "0", 10)) * 60 + parseInt(md[3] || "0", 10)) * 1000;
    var genreRe = /href="\/(?:cn|en|ja)\/genres\/([^"/]+)"/g, gm;
    while ((gm = genreRe.exec(body)) !== null && tags.length < 8) {
      var gname = safeDecode(gm[1]);
      if (tags.indexOf(gname) < 0) tags.push(gname);
    }
    if (!title) title = rawId.toUpperCase();
  }
  title = stripTags(title).replace(/\s*[-|]\s*(Pornhub|XVideos|MissAV).*$/i, "").trim() || rawId;
  return {
    site: siteKey, rawId: rawId, title: title,
    cover: absolute(cover, base || SITES[siteKey].base),
    desc: stripTags(desc).slice(0, 500), durationMs: durationMs, tags: tags,
  };
}
function fetchDetailInfo(siteKey, rawId, deadlineAt) {
  var cacheKey = cacheKeyOf("detail", siteKey, rawId);
  var cached = staleGet(cacheKey);
  if (cached && isRecord(cached.data) && cached.data.title && cached.ageMs < DETAIL_FRESH_MS) {
    return cached.data;
  }
  try {
    var result = fetchForSite(siteKey, detailPath(siteKey, rawId), {
      deadlineAt: deadlineAt || (Date.now() + 12000),
      timeoutMs: 7000,
      limit: siteKey === "ph" ? 4 * 1024 * 1024 : 2 * 1024 * 1024,
      validate: function (body) {
        var bad = detailCheck(siteKey, body);
        if (bad) return bad;
        return { ok: true, value: parseDetail(siteKey, rawId, body, SITES[siteKey].base) };
      },
    });
    var info = result.value;
    info.base = result.base;
    staleSet(cacheKey, info, DETAIL_STALE_MS);
    return info;
  } catch (e) {
    if (cached && isRecord(cached.data) && cached.data.title && !(e && e.notFound)) return cached.data;
    throw e;
  }
}
function detail(sourceId) {
  var parsed = parseSourceId(sourceId);
  if (!parsed || !parsed.rawId) throw new Error("无效的 MissAV 影片 ID");
  var info;
  try {
    info = fetchDetailInfo(parsed.site, parsed.rawId);
  } catch (e) {
    if (e && e.notFound) throw e;
    // 详情页拉不到不白屏：最小详情 + 章节，播放时 resolve 再取流
    info = { site: parsed.site, rawId: parsed.rawId, title: parsed.rawId.toUpperCase(),
      cover: "", desc: "", durationMs: 0, tags: [SITES[parsed.site].name] };
  }
  var sid = parsed.site + ":" + parsed.rawId;
  var drama = makeDrama(parsed.site, parsed.rawId, info.title, info.cover, info.durationMs, "");
  drama.desc = info.desc || "";
  drama.intro = info.desc || "";
  drama.tags = info.tags && info.tags.length ? info.tags : [SITES[parsed.site].name];
  var chapter = {
    id: host.chapterId(sid, sid),
    source: host.source,
    sourceId: sid,
    title: "正片",
    videoUrl: "missav://" + parsed.site + "/" + parsed.rawId,
    referer: detailUrl(parsed.site, parsed.rawId, info.base),
    mediaType: "hls",
    currentEpisode: 1,
    durationMs: info.durationMs || 0,
  };
  return { drama: drama, chapters: [chapter] };
}

/* ---------------- 取流：真实档位，最高优先 ---------------- */
function widthForHeight(h) {
  if (h >= 2160) return 3840;
  if (h >= 1440) return 2560;
  if (h >= 1080) return 1920;
  if (h >= 720) return 1280;
  if (h >= 480) return 854;
  if (h >= 360) return 640;
  return 426;
}
function snapQuality(h) {
  // 只在标准档附近才归档：旧版 540p 标 720、864p 标 1080，是虚标
  var tiers = [240, 360, 480, 720, 1080, 1440, 2160];
  for (var i = 0; i < tiers.length; i++) if (Math.abs(h - tiers[i]) <= 24) return tiers[i];
  return h;
}
function variantOf(url, siteKey, height, type, referer, width) {
  // 档位按短边标：竖屏 720x1280 是 720 档不是 1280 档；宽高字段保留真实值
  var shortSide = height > 0 && width > 0 ? Math.min(height, width) : height;
  var q = shortSide > 0 ? snapQuality(shortSide) : 720;
  var kind = type || (/\.m3u8(?:[?#]|$)/i.test(url) ? "hls" : "mp4");
  return {
    url: url,
    referer: referer,
    userAgent: UA,
    credentials: { referer: referer, userAgent: UA },
    headers: { "User-Agent": UA, Referer: referer },
    quality: q,
    width: width > 0 ? width : widthForHeight(q),
    height: height > 0 ? height : q,
    definition: q,
    resolution: q + "p",
    qualityLabel: q + "p",
    codec: "h264",
    type: kind,
    lineName: SITES[siteKey].name + " " + q + "p",
    // 同档选流提示（宿主只拿 bitrate 比同档，不展示）：iOS max 同参取最后一条、
    // 安卓 maxByOrNull 取第一条，靠排序顾不了两边；master 有 BANDWIDTH 时用真值覆盖
    bitrate: kind === "hls" ? 2 : 1,
    unknownQuality: !(height > 0),
    siteId: siteKey,
    backupUrls: [],
  };
}
function codecRank(v) { return v.codec === "h264" || !v.codec ? 0 : 1; }
function variantCmp(a, b) {
  if (b.quality !== a.quality) return b.quality - a.quality;
  if (!!a.unknownQuality !== !!b.unknownQuality) return a.unknownQuality ? 1 : -1;
  if (codecRank(a) !== codecRank(b)) return codecRank(a) - codecRank(b);
  if ((b.bitrate || 0) !== (a.bitrate || 0)) return (b.bitrate || 0) - (a.bitrate || 0);
  return (a.type === "hls" ? 0 : 1) - (b.type === "hls" ? 0 : 1);
}
function planFromVariants(variants, durationMs) {
  var seen = {};
  variants = variants.filter(function (v) {
    if (!v.url || seen[v.url]) return false;
    seen[v.url] = true;
    return true;
  });
  if (!variants.length) throw new Error("未找到可播放地址");
  // 猜档的自适应 master 只在没有已知高档时才留：已知档已到 720+ 时，
  // 一条标着 720 的 unknown 只会污染切换列表（切过去不知道是几档）；
  // 已知档全在 720 以下时它多半藏着更高档，留作默认并标降级短缓存。
  var knownMax = 0;
  variants.forEach(function (v) { if (!v.unknownQuality && v.quality > knownMax) knownMax = v.quality; });
  if (knownMax >= 720) variants = variants.filter(function (v) { return !v.unknownQuality; });
  variants.sort(variantCmp);
  // 同档只留最优一条进切换列表（720 HLS + 720 MP4 两条同名档切了跟没切一样）；
  // 被去重的同档备线进该档 backupUrls，最高档失效先退同档、再退低档
  var tiers = [], byQuality = {};
  variants.forEach(function (v) {
    var kept = byQuality[v.quality];
    if (!kept) { byQuality[v.quality] = v; tiers.push(v); }
    else if (kept.backupUrls.length < 2) kept.backupUrls.push(v.url);
  });
  tiers.forEach(function (v, i) {
    for (var j = i + 1; j < tiers.length && v.backupUrls.length < 3; j++) {
      if (v.backupUrls.indexOf(tiers[j].url) < 0) v.backupUrls.push(tiers[j].url);
    }
  });
  var first = tiers[0];
  var plan = {
    url: first.url, referer: first.referer, userAgent: UA,
    credentials: first.credentials, headers: first.headers,
    quality: first.quality, width: first.width, height: first.height,
    definition: first.definition, resolution: first.resolution,
    qualityLabel: first.qualityLabel, codec: first.codec || "h264", type: first.type,
    backupUrls: first.backupUrls,
    variants: tiers, officialTiers: tiers,
    qualityList: tiers, qualities: tiers,
    officialMax: knownMax > 0 ? knownMax : first.quality,
    isOfficialMax: !first.unknownQuality,
    qualitySource: first.unknownQuality ? "adaptive" : "official",
  };
  if (first.unknownQuality) plan.degraded = true;
  if (durationMs > 0) plan.durationMs = durationMs;
  return plan;
}
/* master 播放列表真实档位 */
function playlistVariants(playlist, playlistUrl, siteKey, referer) {
  var lines = String(playlist || "").split(/\r?\n/);
  var variants = [];
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim();
    if (line.indexOf("#EXT-X-STREAM-INF") !== 0) continue;
    var res = line.match(/RESOLUTION=(\d+)x(\d+)/i);
    var uri = "";
    for (var j = i + 1; j < lines.length; j++) {
      var cand = lines[j].trim();
      if (!cand || cand.charAt(0) === "#") continue;
      uri = cand;
      break;
    }
    if (!uri) continue;
    var height = res ? parseInt(res[2], 10) : 0;
    var width = res ? parseInt(res[1], 10) : 0;
    if (!height) {
      // 无 RESOLUTION 时只认官方文件名自带的档位（hls-1080p.m3u8 这类），不猜
      var fm = uri.match(/[-_/](\d{3,4})p(?:[-_./?#]|$)/i);
      if (fm) height = parseInt(fm[1], 10);
    }
    var url = /^https?:\/\//i.test(uri) ? uri
      : uri.indexOf("//") === 0 ? "https:" + uri
      : uri.charAt(0) === "/" ? (playlistUrl.match(/^https?:\/\/[^/]+/i) || [""])[0] + uri
      : playlistUrl.replace(/[?#].*$/, "").replace(/[^/]*$/, "") + uri;
    var v = variantOf(url, siteKey, height, "hls", referer, width);
    var bw = line.match(/(?:^|[:,])BANDWIDTH=(\d+)/i);
    if (bw) v.bitrate = parseInt(bw[1], 10); // master 真码率：同高不同码率时选高的
    var codecs = line.match(/CODECS="([^"]+)"/i);
    if (codecs) {
      if (/avc1/i.test(codecs[1])) v.codec = "h264";
      else if (/hvc1|hev1/i.test(codecs[1])) v.codec = "hevc";
      else if (/av01/i.test(codecs[1])) v.codec = "av1";
      else if (/vp0?9/i.test(codecs[1])) v.codec = "vp9";
    }
    variants.push(v);
  }
  // 有真实档位时，无档位变体（纯音频轨/信息缺失）不许冒充 720 档抢默认
  if (variants.some(function (v) { return !v.unknownQuality; })) {
    variants = variants.filter(function (v) { return !v.unknownQuality; });
  }
  return variants;
}
function expandMaster(url, siteKey, referer, deadlineAt) {
  // 拉 master 展开真实档位；失败就单档返回 master 本身（播放器自适应）
  try {
    var result = fetchSite(siteKey, url, {
      deadlineAt: deadlineAt, timeoutMs: 4000, referer: referer,
      accept: "application/vnd.apple.mpegurl,*/*;q=0.8",
      limit: 512 * 1024,
      validate: function (body) {
        return body.indexOf("#EXTM3U") >= 0
          ? { ok: true, value: body } : { ok: false, reason: "不是播放列表" };
      },
    });
    var variants = playlistVariants(result.body, url, siteKey, referer);
    if (variants.length > 0) {
      // master 本身也保留为自适应档（同最高档，排在具体档之后靠去重保留）
      return variants;
    }
  } catch (e) {}
  return [variantOf(url, siteKey, 0, "hls", referer)];
}

/* Pornhub：mediaDefinitions JSON 全档 */
function extractJsonArrayAfter(body, marker) {
  var start = body.indexOf(marker);
  if (start < 0) return null;
  var bracket = body.indexOf("[", start);
  if (bracket < 0) return null;
  var depth = 0, inStr = false, esc = false;
  for (var i = bracket; i < body.length; i++) {
    var ch = body.charAt(i);
    if (inStr) {
      if (esc) esc = false;
      else if (ch === "\\") esc = true;
      else if (ch === '"') inStr = false;
      continue;
    }
    if (ch === '"') inStr = true;
    else if (ch === "[") depth++;
    else if (ch === "]") {
      depth--;
      if (depth === 0) {
        try { return JSON.parse(body.slice(bracket, i + 1)); } catch (e) { return null; }
      }
    }
  }
  return null;
}
function phVariants(body, referer, deadlineAt) {
  var defs = extractJsonArrayAfter(body, '"mediaDefinitions"') || [];
  var variants = [];
  defs.forEach(function (d) {
    if (!isRecord(d) || !d.videoUrl) return;
    var url = decodeEntities(String(d.videoUrl)).replace(/\\\//g, "/");
    if (d.remote || /\/get_media(?:[?#]|$)/i.test(url)) return; // 间接下载口，同档已有直达 HLS，不用它冒充档位
    var quality = parseInt(d.quality, 10) || 0;
    if (!quality && Array.isArray(d.quality) && d.quality.length) quality = parseInt(d.quality[0], 10) || 0;
    var height = parseInt(d.height, 10) || quality;
    if (!height) {
      var qm = url.match(/(\d{3,4})P_/i);
      if (qm) height = parseInt(qm[1], 10);
    }
    if (!height) return; // 无档位信息，不猜
    variants.push(variantOf(url, "ph", height, d.format === "mp4" ? "mp4" : "hls", referer,
      parseInt(d.width, 10) || 0));
  });
  if (!variants.length) {
    var m3u8 = body.match(/https?:\\?\/\\?\/[^"'\s]+?\.m3u8[^"'\s]*/);
    if (m3u8) variants.push(variantOf(m3u8[0].replace(/\\\//g, "/"), "ph", 0, "hls", referer));
    return variants;
  }
  // 展开最高档 HLS 的 master（PH 每档一个 master、通常单变体）：补真码率/真实分辨率，
  // 万一官方只在 master 里藏了更高档也能捡回来。只多一刀 CDN 请求，失败就用 defs 原样。
  var top = null;
  variants.forEach(function (v) {
    if (v.type === "hls" && (!top || v.quality > top.quality)) top = v;
  });
  if (top && deadlineAt) {
    var expanded = expandMaster(top.url, "ph", referer, deadlineAt);
    expanded.forEach(function (ev) {
      if (ev.unknownQuality) return;
      var same = null;
      variants.forEach(function (v) { if (v.quality === ev.quality && v.type === "hls") same = v; });
      if (same) {
        if (ev.bitrate > 2) same.bitrate = ev.bitrate;
        same.width = ev.width; same.height = ev.height; same.codec = ev.codec;
      } else {
        variants.push(ev); // master 里有 defs 没列的档，补进切换列表
      }
    });
  }
  return variants;
}

/* XVideos：HLS master + MP4 高/低档 */
function mp4TierOf(url) {
  // MP4 档位只认官方文件名（video_360p.mp4 这类）：2026-12-23 实测 UrlHigh
  // 实际是 360p、UrlLow 是 240p，旧版猜 720/360 是虚标。认不出就标 unknown。
  var m = String(url).match(/[-_/](\d{3,4})p(?:[-_./?#]|$)/i);
  return m ? parseInt(m[1], 10) : 0;
}
function xvVariants(body, referer, deadlineAt) {
  var variants = [];
  var hls = body.match(/setVideoHLS\('([^']+)'\)/);
  if (hls) variants = variants.concat(expandMaster(hls[1], "xv", referer, deadlineAt));
  var high = body.match(/setVideoUrlHigh\('([^']+)'\)/);
  if (high) variants.push(variantOf(high[1], "xv", mp4TierOf(high[1]), "mp4", referer));
  var low = body.match(/setVideoUrlLow\('([^']+)'\)/);
  if (low && (!high || low[1] !== high[1])) {
    variants.push(variantOf(low[1], "xv", mp4TierOf(low[1]), "mp4", referer));
  }
  return variants;
}

/* MissAV：页面 m3u8 / packed eval 解包 / 封面 uuid 的 surrit 列表（拉通才用） */
function unpackPacked(body) {
  var m = String(body).match(/eval\(function\(p,a,c,k,e,d\)\{[\s\S]*?\}\('([\s\S]*?)',(\d+),(\d+),'([^']*)'\.split\('\|'\)/);
  if (!m) return "";
  var p = m[1].replace(/\\'/g, "'");
  var a = parseInt(m[2], 10), c = parseInt(m[3], 10);
  var k = m[4].split("|");
  function encode(n) {
    return (n < a ? "" : encode(Math.floor(n / a))) +
      ((n % a) > 35 ? String.fromCharCode((n % a) + 29) : (n % a).toString(36));
  }
  while (c--) {
    if (k[c]) p = p.replace(new RegExp("\\b" + encode(c) + "\\b", "g"), k[c]);
  }
  return p;
}
function missVariants(body, referer, deadlineAt) {
  var texts = [body, unpackPacked(body)];
  var urls = [];
  texts.forEach(function (text) {
    if (!text) return;
    var re = /https?:\\?\/\\?\/[^\s"'<>]+?\.m3u8(?:\?[^\s"'<>]*)?/gi;
    var m;
    while ((m = re.exec(text)) !== null) {
      var url = m[0].replace(/\\\//g, "/");
      if (urls.indexOf(url) < 0) urls.push(url);
    }
  });
  if (!urls.length) {
    // packed 词表反转法（yt-dlp 插件/油猴同法，不执行远程 JS）
    var token = body.match(/m3u8\|([a-f0-9|]+)\|com\|(surrit|nineyu|fourhoi)\|https/i);
    if (token) {
      var uuidFromToken = token[1].split("|").reverse().join("-");
      if (/^[0-9a-f-]{36}$/i.test(uuidFromToken)) {
        urls.push("https://" + token[2].toLowerCase() + ".com/" + uuidFromToken + "/playlist.m3u8");
      }
    }
  }
  if (!urls.length) {
    var uuid = body.match(/(?:surrit|nineyu|fourhoi)(?:\.com|\.store)\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\//i) ||
      body.match(/surrit\.com\/([0-9a-f-]{36})\//i);
    if (uuid) urls.push("https://surrit.com/" + uuid[1] + "/playlist.m3u8");
  }
  var variants = [];
  for (var i = 0; i < Math.min(urls.length, 2); i++) {
    variants = variants.concat(expandMaster(urls[i], "miss", referer, deadlineAt));
    if (variants.length > 1) break;
  }
  return variants;
}

function resolveMedia(task) {
  task = task || {};
  var chapter = isRecord(task.chapter) ? task.chapter : {};
  var parsed = parseSourceId(chapter.videoUrl) || parseSourceId(chapter.sourceId) ||
    parseSourceId(task.sourceId) || parseSourceId(chapter.id) || parseSourceId(task.dramaId);
  if (!parsed || !parsed.rawId) throw new Error("MissAV 取流参数无效");
  var siteKey = parsed.site, rawId = parsed.rawId;
  var deadlineAt = Date.now() + 13500;

  // 签名地址短缓存：10 分钟内复用，过期必重取
  var planKey = cacheKeyOf("plan", siteKey, rawId);
  var cachedPlan = staleGet(planKey);
  if (cachedPlan && isRecord(cachedPlan.data) && cachedPlan.data.url &&
      cachedPlan.ageMs < (cachedPlan.data.degraded ? 90 * 1000 : 10 * 60 * 1000)) {
    return cachedPlan.data;
  }

  var result = fetchForSite(siteKey, detailPath(siteKey, rawId), {
    // 三站都要拉 master 展开真档（PH 展开最高档）：详情页不许把预算吃完，
    // 旧版吃完就只能交个猜的 720
    deadlineAt: deadlineAt - 3000,
    timeoutMs: 7000,
    limit: siteKey === "ph" ? 4 * 1024 * 1024 : 2 * 1024 * 1024,
    validate: function (body) {
      if (body.length <= 300) return { ok: false, reason: "详情页过短" };
      var bad = detailCheck(siteKey, body); // 验证页换镜像，别拿它去提流再报「需登录」
      return bad || { ok: true, value: body };
    },
  });
  var referer = detailUrl(siteKey, rawId, result.base);
  var info = parseDetail(siteKey, rawId, result.body, result.base);
  var variants;
  if (siteKey === "ph") variants = phVariants(result.body, referer, deadlineAt);
  else if (siteKey === "xv") variants = xvVariants(result.body, referer, deadlineAt);
  else variants = missVariants(result.body, referer, deadlineAt);
  if (!variants.length) {
    throw new Error(SITES[siteKey].name + " 未找到可播放地址（可能需登录/地区限制）");
  }
  var plan = planFromVariants(variants, info.durationMs || Number(chapter.durationMs) || 0);
  if (variants.every(function (v) { return v.unknownQuality; })) plan.degraded = true;
  try {
    var finished = host.finishMedia({ url: plan.url, referer: plan.referer, credentials: plan.credentials });
    if (finished && typeof finished.playlist === "string" && finished.playlist) {
      plan.playlist = finished.playlist;
      if (plan.variants.length) plan.variants[0].playlist = finished.playlist;
    }
    if (finished && Number(finished.durationMs) > 0 && !plan.durationMs) plan.durationMs = Number(finished.durationMs);
  } catch (e) {}
  staleSet(planKey, plan, 30 * 60 * 1000);
  staleSet(cacheKeyOf("detail", siteKey, rawId),
    Object.assign(info, { base: result.base }), DETAIL_STALE_MS);
  try { host.log("missav.playback.ready " + siteKey + " q=" + plan.quality + " variants=" + plan.variants.length); } catch (e) {}
  return plan;
}

function warmup() { return { ok: true, deviceId: "", installId: "" }; }
function seasons() { return []; }
function catalogState() {
  var learned = staleGet(cacheKeyOf("miss", "base"));
  return { version: 1, adapter: "missav", missBase: learned && isRecord(learned.data) ? learned.data.base : "" };
}
function restoreCatalogState(raw) {
  if (isRecord(raw) && (SITES.miss ? SITES.miss.mirrors : []).indexOf(raw.missBase) >= 0) {
    staleSet(cacheKeyOf("miss", "base"), { base: raw.missBase }, 7 * 24 * 60 * 60 * 1000);
  }
  return null;
}

module.exports = {
  categories: categories,
  validCategory: validCategory,
  catalogPage: catalogPage,
  search: search,
  suggestions: suggestions,
  rankingPage: rankingPage,
  recommendations: recommendations,
  validRecommendation: validRecommendation,
  detail: detail,
  resolveMedia: resolveMedia,
  coverAddress: coverAddress,
  needsExtraMetadata: needsExtraMetadata,
  seasons: seasons,
  warmup: warmup,
  catalogState: catalogState,
  restoreCatalogState: restoreCatalogState,
};
