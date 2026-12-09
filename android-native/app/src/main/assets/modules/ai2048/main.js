const API = "https://mdaiapi.2346dv1m.work/api/v1";
// Prefer img./acfan. mirrors for covers (same path works on multiple CDNs)
const CDN = "https://acfan.ymkizv84.work/";
const CDN_FALLBACKS = [
  "https://acfan.ymkizv84.work/",
  "https://madou.ymkizv84.work/",
  "https://img.ymkizv84.work/",
  "https://cdn.ymkizv84.work/",
];
const M3U8_PROXY = "https://gwbe.jw5cqzrc.work/api/resource-pool/m3u8/decode/by/path";
const UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36";

// type: home | category | drama (AI短剧 only)
const CATS = [
  { id: "latest", name: "最近更新", type: "home" },
  { id: "drama", name: "AI短剧", type: "drama" },
  { id: "27", name: "每日更新", type: "category" },
  { id: "1", name: "国产自拍", type: "category" },
  { id: "21", name: "反差母狗", type: "category" },
  { id: "4", name: "探花大神", type: "category" },
  { id: "7", name: "91大神", type: "category" },
  { id: "6", name: "麻豆原创AI", type: "category" },
  { id: "10", name: "麻豆x性吧原创", type: "category" },
  { id: "9", name: "麻豆传媒", type: "category" },
  { id: "13", name: "清纯少女", type: "category" },
  { id: "22", name: "白虎嫩妹", type: "category" },
  { id: "18", name: "白虎少女", type: "category" },
  { id: "23", name: "家庭乱伦", type: "category" },
  { id: "24", name: "熟女偷情", type: "category" },
  { id: "17", name: "媚黑母狗", type: "category" },
  { id: "14", name: "重口调教", type: "category" },
  { id: "20", name: "破解偷拍", type: "category" },
  { id: "19", name: "黑料吃瓜", type: "category" },
  { id: "15", name: "直播大秀", type: "category" },
  { id: "16", name: "网红主播", type: "category" },
  { id: "25", name: "网黄原创", type: "category" },
  { id: "2", name: "AV中文字幕", type: "category" },
  { id: "8", name: "AV无码流出", type: "category" },
  { id: "28", name: "世界杯专栏", type: "category" },
];

function headers() {
  return {
    "User-Agent": UA,
    Accept: "application/json, text/plain, */*",
    Referer: "https://2048ai.vip/",
    Origin: "https://2048ai.vip",
    "X-Visitor-Id": "guoapp-ai2048",
  };
}

// ---- 1.0.8 域名自适应 ----
// 主域名/API/CDN/代理多候选；响应里出现的新域名自动学习并持久化
// (host.saveState)，旧域名失效自动换下一个候选。
// 注意：宿主只允许 manifest hosts 白名单内的域名，通配族内
// (*.2346dv1m.work / *.ymkizv84.work / *.jw5cqzrc.work /
// *.w0f50nmh.work) 的新域名可直接生效；族外域名只记录不使用，
// 需更新 manifest 后才能访问。
const DOMAIN_FAMILIES = ["2346dv1m.work", "ymkizv84.work", "jw5cqzrc.work", "w0f50nmh.work", "2048ai.vip"];
let _domains = null;
let _candMemo = null;
function loadDomains() {
  if (_domains) return _domains;
  _domains = { api: ["mdaiapi.2346dv1m.work"], cdn: [], proxy: ["gwbe.jw5cqzrc.work"] };
  try {
    const saved = JSON.parse(host.loadState("ai2048-domains") || "{}");
    ["api", "cdn", "proxy"].forEach(function (k) {
      if (Array.isArray(saved[k])) {
        saved[k].forEach(function (h) {
          if (h && _domains[k].indexOf(h) < 0) _domains[k].push(h);
        });
      }
    });
  } catch (e) {}
  return _domains;
}
function saveDomains() {
  try { host.saveState("ai2048-domains", JSON.stringify(loadDomains())); } catch (e) {}
}
function hostAllowed(h) {
  h = String(h || "").toLowerCase();
  return DOMAIN_FAMILIES.some(function (f) { return h === f || h.endsWith("." + f); });
}
function learnHost(kind, h) {
  h = String(h || "").toLowerCase().trim();
  if (!h || !hostAllowed(h)) return;
  const d = loadDomains();
  if (d[kind].indexOf(h) < 0) {
    d[kind].push(h);
    if (d[kind].length > 8) d[kind] = d[kind].slice(-8);
    saveDomains();
  }
}
function promoteHost(kind, h) {
  _candMemo = null;
  const d = loadDomains();
  const i = d[kind].indexOf(h);
  if (i > 0) { d[kind].splice(i, 1); d[kind].unshift(h); saveDomains(); }
  else if (i < 0) { learnHost(kind, h); promoteHost(kind, h); }
}
function learnFromText(text) {
  const re = /https?:\/\/([a-z0-9.-]+)([^\s"'\\]*)/gi;
  let m;
  let n = 0;
  while ((m = re.exec(String(text || ""))) && n < 200) {
    n++;
    const h = m[1].toLowerCase();
    const rest = m[2] || "";
    if (!hostAllowed(h)) continue;
    if (rest.indexOf("m3u8/decode") >= 0) learnHost("proxy", h);
    else if (rest.indexOf("/api/") >= 0 || /^(mdaiapi|api|gw)/.test(h)) learnHost("api", h);
    else if (h.endsWith(".ymkizv84.work")) learnHost("cdn", h);
  }
}
function apiCandidates() {
  return loadDomains().api.slice(0, 3).map(function (h) { return "https://" + h + "/api/v1"; });
}
function apiBase() { return apiCandidates()[0] || API; }
function proxyCandidates() {
  return loadDomains().proxy.slice(0, 2).map(function (h) {
    return "https://" + h + "/api/resource-pool/m3u8/decode/by/path";
  });
}
function cdnCandidates() {
  const learned = loadDomains().cdn.map(function (h) { return "https://" + h + "/"; });
  const all = learned.concat(CDN_FALLBACKS);
  const seen = {};
  return all.filter(function (u) { if (seen[u]) return false; seen[u] = 1; return true; }).slice(0, 5);
}

const _learnedPaths = {};
// 1.0.7: host 内存缓存（列表短缓存、详情长缓存）+ 重试退避 + 超时递减
function cacheTtl(path) {
  if (path.indexOf("/search") === 0) return 180000; // 1.0.9 列表缓存3分钟，返回/刷新/分页回看零等待
  if (path.indexOf("/videos/") === 0 || path.indexOf("/short-dramas/") === 0) return 300000;
  return 120000;
}
function getJson(path, opts) {
  const key = "ai2048:" + path;
  try {
    const hit = host.cacheGet(key);
    if (hit) return JSON.parse(hit);
  } catch (e) { /* 缓存不可用不阻断 */ }
  const bases = path.indexOf("http") === 0 ? [""] : apiCandidates();
  let lastErr = null;
  for (let c = 0; c < bases.length; c++) {
    const url = bases[c] ? bases[c] + path : path;
    const timeouts = (opts && opts.timeouts) ? (c === 0 ? opts.timeouts : [3000]) : (c === 0 ? [6000, 4000] : [4000]);
    for (let attempt = 0; attempt < timeouts.length; attempt++) {
      try {
        const res = host.fetch({ url: url, method: "GET", headers: headers(), timeoutMs: timeouts[attempt] });
        // 1.0.9: 域名学习限频——同 path 只学一次、只扫前 20KB，避免每次请求全量正则
        if (!_learnedPaths[path]) {
          _learnedPaths[path] = 1;
          learnFromText(String(res.body || "").slice(0, 20000));
        }
        if (res.status === 429 || res.status >= 500) throw new Error("HTTP " + res.status + " " + path);
        if (res.status < 200 || res.status >= 300) {
          const err = new Error("HTTP " + res.status + " " + path);
          err.noRetry = true;
          throw err;
        }
        let body;
        try { body = JSON.parse(res.body); } catch (e) { throw new Error("非 JSON: " + path); }
        if (body && body.code !== 200 && body.code !== undefined) {
          const apiErr = new Error(body.message || "接口错误 " + body.code);
          apiErr.noRetry = body.code >= 400 && body.code < 500;
          throw apiErr;
        }
        const data = body && body.data !== undefined ? body.data : body;
        if (bases[c]) promoteHost("api", bases[c].replace(/^https?:\/\//, "").replace(/\/.*$/, ""));
        try { host.cacheSet(key, JSON.stringify(data), cacheTtl(path)); } catch (e) {}
        return data;
      } catch (e) {
        lastErr = e;
        if (e && e.noRetry) break;
      }
    }
    if (lastErr && lastErr.noRetry) break;
    // 当前 API 域名失效，自动换下一个候选
  }
  throw lastErr || new Error("请求失败 " + path);
}

function absMedia(u) {
  if (!u) return "";
  u = String(u).trim();
  if (u.indexOf("//") === 0) u = "https:" + u;
  if (u.indexOf("http") === 0) return u;
  return "https://madou.ymkizv84.work/" + u.replace(/^\//, "");
}

/** Most video covers are XOR-obfuscated on CDN; must use site image proxy.
 *  Only plain drama covers under hr-ai/ can use direct URL. */
function coverOf(raw) {
  raw = String(raw || "").trim();
  if (!raw) return "";
  if (raw.indexOf("//") === 0) raw = "https:" + raw;
  let path = raw.replace(/^https?:\/\/[^/]+\//, "").replace(/^\//, "");
  // plain AI/drama covers
  if (/^hr-ai\//i.test(path)) {
    if (/^https?:\/\//i.test(raw)) return raw;
    return "https://madou.ymkizv84.work/" + path;
  }
  // everything else (jhimage/image/spf/spc/spb/jpd/...) goes through decrypt proxy
  if (path) {
    return apiBase() + "/image/proxy?path=" + encodeURIComponent(path) + "&size=original";
  }
  return raw;
}

/** Convert raw videoUrl (full or relative jpd/... m3u8) to playable proxy URL */
function toPlayUrl(raw) {
  if (!raw) return "";
  raw = String(raw).trim();
  // already proxied
  if (raw.indexOf("m3u8/decode/by/path") >= 0 || raw.indexOf("/m3u8/proxy") >= 0) return raw;
  let path = raw;
  // strip known CDN hosts to get relative path
  path = path.replace(/^https?:\/\/[^/]+\//, "");
  path = path.replace(/^\//, "");
  // only proxy m3u8 paths that look like CDN keys
  if (/\.m3u8(\?|$)/i.test(path) || /^(jpd|jpe|jpg)\//i.test(path)) {
    return proxyCandidates()[0] + "?path=" + encodeURIComponent(path);
  }
  // fallback absolute
  return absMedia(raw);
}

// ---- 1.0.8 取流强化 ----
// host.fetch 是同步调用，JS 层无法真并行竞速；改为：
// 1) 多线路 variants（代理主线 + CDN 直连镜像）交给播放器，
//    失败时宿主恢复链按 quality 不同切备用线路（故备线 quality 递减）；
// 2) resolve 时对主线做 2.5s 短超时探活，探活失败立即把直连线提前；
// 3) detail 预缓存全部集数 plan、resolve 预缓存下一集，取流零等待；
// 4) resolve 结果缓存 180s，过期自动重取，避免死地址长期复用。
function rawPathOf(raw) {
  raw = String(raw || "").trim();
  const m = /[?&]path=([^&]+)/.exec(raw);
  if (m && raw.indexOf("m3u8/decode/by/path") >= 0) {
    try { return decodeURIComponent(m[1]); } catch (e) { return m[1]; }
  }
  return raw.replace(/^https?:\/\/[^/]+\//, "").replace(/^\//, "");
}

function candidateBases() {
  if (!_candMemo) _candMemo = { proxy: proxyCandidates(), cdn: cdnCandidates() };
  return _candMemo;
}
function candidateUrls(raw) {
  const path = rawPathOf(raw);
  const urls = [];
  const seen = {};
  function push(u) { if (u && !seen[u]) { seen[u] = 1; urls.push(u); } }
  if (/\.m3u8(\?|$)/i.test(path) || /^(jpd|jpe|jpg)\//i.test(path)) {
    const bases = candidateBases();
    bases.proxy.forEach(function (px) { push(px + "?path=" + encodeURIComponent(path)); });
    // CDN 直连镜像（同 path 多域名，代理挂了直连兜底）
    bases.cdn.forEach(function (cdn) { push(cdn + path); });
  } else {
    push(absMedia(raw));
  }
  return urls.slice(0, 5);
}

// ---- 1.0.10 画质 ----
// 实测接口（search/detail/episode）只下发单个 videoUrl，无 quality/
// resolution/width/height 等多档字段；m3u8 为单档 media playlist
// （无 EXT-X-STREAM-INF master 多档），源站即单档上限，模块无法
// 凭空升清晰度。以下做自适应：接口若下发多档字段或地址带画质
// 标记，自动选最高档为主线、其余递减为备线；单档时按地址标记
// 如实标注，无标记维持 720 标注（仅显示/切线用，不缩放画面）。
function qualityOfString(v) {
  const m = /(2160|1440|1080|720|540|480|360|240)\s*p?/i.exec(String(v || ""));
  return m ? parseInt(m[1], 10) : 0;
}
function qualityOfObj(o) {
  if (!o || typeof o !== "object") return 0;
  const keys = ["quality", "resolution", "definition", "height", "qualityLabel", "label", "name"];
  for (let i = 0; i < keys.length; i++) {
    const q = qualityOfString(o[keys[i]]);
    if (q) return q;
    const n = Number(o[keys[i]]);
    if (n >= 240 && n <= 2160) return n;
  }
  if (Number(o.width) > 0 && Number(o.height) > 0) return Math.min(Number(o.width), Number(o.height));
  return 0;
}
function collectQualityCandidates(o) {
  const out = [];
  if (!o || typeof o !== "object") return out;
  const arrayKeys = ["videoUrls", "qualities", "definitions", "playUrls", "streams", "variants", "sources"];
  arrayKeys.forEach(function (k) {
    const arr = o[k];
    if (Array.isArray(arr)) {
      arr.forEach(function (it) {
        if (typeof it === "string" && it) out.push({ url: it, quality: qualityOfString(it) });
        else if (it && typeof it === "object") {
          const u = it.url || it.videoUrl || it.playUrl || it.src || it.m3u8 || "";
          if (u) out.push({ url: String(u), quality: qualityOfObj(it) || qualityOfString(u) });
        }
      });
    } else if (arr && typeof arr === "object") {
      Object.keys(arr).forEach(function (qk) {
        const v = arr[qk];
        const u = typeof v === "string" ? v : (v && (v.url || v.videoUrl || v.playUrl || v.src)) || "";
        if (u) out.push({ url: String(u), quality: qualityOfString(qk) || qualityOfObj(v) || qualityOfString(u) });
      });
    }
  });
  // 去重并按画质降序（未知画质排最后）
  const seen = {};
  return out.filter(function (c) {
    if (seen[c.url]) return false;
    seen[c.url] = 1;
    return true;
  }).sort(function (a, b) { return (b.quality || 0) - (a.quality || 0); });
}
function bestRawUrl(o, fallback) {
  const cands = collectQualityCandidates(o);
  if (cands.length && (cands[0].quality > 0 || cands.length > 1)) return cands[0].url;
  return fallback || (cands[0] && cands[0].url) || "";
}
// 1.0.11 适配绿果宿主：MediaPlan.parse 读 url/quality/referer/
// credentials{cookie,origin,referer,userAgent}/durationMs 与
// variants[] 同名字段；凭据外层+变体都给，时长只取接口现成字段
// （不为时长多拉 playlist，避免取流变慢）。
function planCredentials() {
  return { referer: "https://2048ai.vip/", origin: "https://2048ai.vip", userAgent: UA };
}
function durationMsOf(o) {
  if (!o || typeof o !== "object") return 0;
  const ms = Number(o.durationMs);
  if (ms > 0) return Math.round(ms);
  const sec = Number(o.duration != null ? o.duration : (o.durationSec != null ? o.durationSec : o.length));
  return sec > 0 ? Math.round(sec * 1000) : 0;
}
function buildPlan(raw, qualityHint, durationMs) {
  const urls = candidateUrls(raw);
  if (!urls.length) return null;
  const base = qualityHint || qualityOfString(raw) || 720;
  const plan = {
    url: urls[0],
    referer: "https://2048ai.vip/",
    credentials: planCredentials(),
    quality: base,
    variants: urls.map(function (u, i) {
      return {
        url: u, referer: "https://2048ai.vip/", credentials: planCredentials(),
        quality: Math.max(240, base - i * 20),
      };
    }),
    probed: false,
    ts: Date.now(),
  };
  if (durationMs > 0) {
    plan.durationMs = durationMs;
    plan.variants.forEach(function (v) { v.durationMs = durationMs; });
  }
  return plan;
}
function buildPlanFrom(o, fallbackRaw) {
  const cands = collectQualityCandidates(o);
  const dur = durationMsOf(o);
  if (!cands.length || (cands.length === 1 && !cands[0].quality)) {
    return buildPlan(fallbackRaw || (cands[0] && cands[0].url) || "", qualityOfObj(o), dur);
  }
  // 最高档为主线（含其镜像备线），其余档位递减排后
  const top = buildPlan(cands[0].url, cands[0].quality || qualityOfObj(o), dur);
  if (!top) return buildPlan(fallbackRaw, qualityOfObj(o), dur);
  for (let i = 1; i < cands.length; i++) {
    const urls = candidateUrls(cands[i].url);
    if (urls.length) {
      const variant = {
        url: urls[0], referer: "https://2048ai.vip/", credentials: planCredentials(),
        quality: cands[i].quality || Math.max(240, top.quality - i * 180),
      };
      if (dur > 0) variant.durationMs = dur;
      top.variants.push(variant);
    }
  }
  return top;
}

function probeUrl(url, timeoutMs) {
  try {
    const res = host.fetch({
      url: url, method: "GET", headers: headers(),
      timeoutMs: timeoutMs, limit: 65536, anyStatus: true,
    });
    return res.status >= 200 && res.status < 300 &&
      String(res.body || "").indexOf("#EXTM3U") >= 0;
  } catch (e) { return false; }
}
function probePlan(plan) {
  if (!plan || plan.probed || !plan.url) return plan;
  // 1.0.9: 新鲜 plan 不探活——探活等于播放前多拉一次 m3u8（代理解码慢时
  // 白等 0.5~2.5s），且 variants 备线已交给宿主恢复链自动切换。
  // 仅 plan 超过 150s（接近缓存过期）才短探活主线+最多2条备线。
  const age = Date.now() - (plan.ts || 0);
  if (age < 150000) return plan;
  plan.probed = true;
  if (probeUrl(plan.url, 800)) return plan;
  const variants = plan.variants || [];
  for (let i = 1; i < variants.length && i <= 2; i++) {
    if (probeUrl(variants[i].url, 600)) {
      const winner = variants.splice(i, 1)[0];
      variants.unshift(winner);
      const baseQ = plan.quality || 720;
      variants.forEach(function (v, j) { v.quality = Math.max(240, baseQ - j * 20); });
      plan.url = winner.url;
      const h = (winner.url.match(/^https?:\/\/([^/]+)/) || [])[1];
      if (winner.url.indexOf("m3u8/decode") >= 0) promoteHost("proxy", h);
      else promoteHost("cdn", h);
      break;
    }
  }
  return plan;
}

function resolveCacheKey(type, id, ep) {
  return "ai2048:resolve:" + type + ":" + id + ":" + ep;
}
function cachePlan(type, id, ep, plan) {
  if (!plan) return;
  try { host.cacheSet(resolveCacheKey(type, id, ep), JSON.stringify(plan), 180000); } catch (e) {}
}
function cachedPlan(type, id, ep) {
  try {
    const hit = host.cacheGet(resolveCacheKey(type, id, ep));
    if (hit) {
      const plan = JSON.parse(hit);
      if (plan && plan.url) return plan;
    }
  } catch (e) {}
  return null;
}

function findCat(id) {
  id = String(id || "latest");
  for (let i = 0; i < CATS.length; i++) {
    if (CATS[i].id === id) return CATS[i];
  }
  return null;
}

function itemToDrama(raw) {
  if (!raw || raw.id == null) return null;
  const sourceId = String(raw.id);
  const ct = raw.contentType || (raw.episodeCount > 0 ? "drama" : "video");
  // prefix sourceId with type so detail can distinguish
  const key = ct + ":" + sourceId;
  const title = String(raw.title || "").trim();
  if (!title) return null;

  const drama = {
    id: host.dramaId(key),
    source: host.source,
    sourceId: key,
    title: title,
    name: title,
  };
  if (raw.coverUrl) {
    const c = coverOf(raw.coverUrl);
    if (c) drama.cover = c;
  }
  if (raw.description) {
    drama.intro = String(raw.description);
    drama.desc = String(raw.description);
  }
  const eps = Number(raw.episodeCount);
  if (eps > 0) drama.totalEpisode = eps;
  else if (ct === "video") drama.totalEpisode = 1;
  if (raw.rating != null && Number(raw.rating) > 0) drama.score = String(raw.rating);
  if (raw.viewCount != null) drama.heat = String(raw.viewCount);
  if (raw.completed === true) drama.releaseStatus = "finished";
  else if (raw.completed === false) drama.releaseStatus = "ongoing";
  if (raw.categoryName) drama.categoryName = String(raw.categoryName);
  return drama;
}

// 1.0.9 推荐优化：已看记录（detail/resolve 时记）+ 跨页去重
let _seenIds = null;
function loadSeen() {
  if (_seenIds) return _seenIds;
  _seenIds = {};
  try {
    JSON.parse(host.loadState("ai2048-seen") || "[]").forEach(function (k) { _seenIds[k] = 1; });
  } catch (e) {}
  return _seenIds;
}
function markSeen(key) {
  if (!key) return;
  const seen = loadSeen();
  if (seen[key]) return;
  seen[key] = 1;
  try {
    const keys = Object.keys(seen).slice(-400);
    host.saveState("ai2048-seen", JSON.stringify(keys));
  } catch (e) {}
}
const _pageSeen = {};
function searchApi(page, query, categoryId, contentType, sortBy) {
  page = Math.max(1, page | 0);
  // 推荐/首页一页36条：一次请求喂饱推荐流，减少分页请求次数；分类/搜索24条
  const size = (!query && !categoryId) ? 36 : 24;
  let path =
    "/search?productId=1&page=" +
    page +
    "&size=" + size + "&contentType=" +
    encodeURIComponent(contentType || "all") +
    "&sortBy=" +
    encodeURIComponent(sortBy || "latest");
  if (query) path += "&q=" + encodeURIComponent(query);
  else path += "&q=";
  if (categoryId) path += "&categoryId=" + encodeURIComponent(categoryId);
  const data = getJson(path, { timeouts: [5000, 3000] }); // 列表预算：首试5s+重试3s封顶
  const rows = (data && data.items) || [];
  const items = [];
  const seen = {};
  for (let i = 0; i < rows.length; i++) {
    const d = itemToDrama(rows[i]);
    if (d && !seen[d.sourceId]) { seen[d.sourceId] = 1; items.push(d); }
  }
  const total = Number(data && (data.total != null ? data.total : data.totalCount));
  const hasMore = total > 0 ? page * size < total : rows.length >= size;
  // 跨页去重（同分类连续翻页时剔除已出现条目）+ 已看沉底（不删除防空页）
  let out = items;
  if (!query) {
    const pk = (categoryId || contentType || "all") + ":" + (sortBy || "");
    if (page === 1) _pageSeen[pk] = {};
    const ps = _pageSeen[pk] || (_pageSeen[pk] = {});
    out = items.filter(function (d) {
      if (page > 1 && ps[d.sourceId]) return false;
      ps[d.sourceId] = 1;
      return true;
    });
    const seen = loadSeen();
    const fresh = out.filter(function (d) { return !seen[d.sourceId]; });
    const watched = out.filter(function (d) { return seen[d.sourceId]; });
    if (fresh.length) out = fresh.concat(watched);
  }
  return { items: out, hasMore: hasMore };
}


/** Called by the app when a cover fails to load.
 *  Drama covers under hr-ai/ are XOR-obfuscated; the app cannot decode them.
 *  Fall back to the first episode's video cover (via image/proxy, already decrypted).
 */
function coverAddress(drama, sourceId) {
  const raw = String(sourceId || (drama && drama.sourceId) || "").trim();
  let type = "video";
  let id = raw;
  const colon = raw.indexOf(":");
  if (colon > 0) {
    type = raw.slice(0, colon);
    id = raw.slice(colon + 1);
  }
  // also accept v-/d- style from older modules
  const match = /^([vd])-(\d+)$/.exec(raw);
  if (match) {
    type = match[1] === "d" ? "drama" : "video";
    id = match[2];
  }
  try {
    if (type === "video" || type === "v") {
      const data = getJson("/videos/" + encodeURIComponent(id));
      return coverOf(data && data.coverUrl);
    }
    const data = getJson("/short-dramas/" + encodeURIComponent(id) + "?productId=1");
    const eps = (data && data.episodes) || [];
    eps.sort(function (a, b) {
      return (Number(a.episodeNo) || 0) - (Number(b.episodeNo) || 0);
    });
    let tried = 0;
    for (let i = 0; i < eps.length && tried < 3; i++) {
      if (!eps[i].videoId) continue;
      tried++;
      try {
        const video = getJson("/videos/" + encodeURIComponent(eps[i].videoId));
        const c = coverOf(video && video.coverUrl);
        if (c) return c;
      } catch (e) { /* try next */ }
    }
    // last resort: drama's own cover (may still be blank)
    return coverOf(data && data.coverUrl);
  } catch (e) {
    return "";
  }
}

module.exports = {
  coverAddress: coverAddress,
  validCategory: function (category) {
    if (!category || category === "" || category === "latest") return true;
    return !!findCat(category);
  },

  categories: function () {
    return CATS.map(function (c) {
      return { id: c.id, name: c.name };
    });
  },

  catalogPage: function (page, category) {
    page = Math.max(1, parseInt(page, 10) || 1);
    category = String(category || "latest");
    const cat = findCat(category);
    if (!cat && category !== "latest" && category !== "") {
      throw new Error("没有分类 " + category);
    }
    if (!cat || cat.type === "home") {
      return searchApi(page, "", null, "all", "latest");
    }
    if (cat.type === "drama") {
      return searchApi(page, "", null, "drama", "latest");
    }
    return searchApi(page, "", cat.id, "all", "latest");
  },

  search: function (page, query) {
    page = Math.max(1, parseInt(page, 10) || 1);
    query = String(query || "").trim();
    if (!query) return { items: [], hasMore: false };
    return searchApi(page, query, null, "all", "relevance");
  },

  detail: function (sourceId) {
    sourceId = String(sourceId || "").trim();
    markSeen(sourceId);
    if (!sourceId) throw new Error("剧集 ID 为空");

    let type = "video";
    let id = sourceId;
    const colon = sourceId.indexOf(":");
    if (colon > 0) {
      type = sourceId.slice(0, colon);
      id = sourceId.slice(colon + 1);
    }

    if (type === "drama") {
      const data = getJson("/short-dramas/" + encodeURIComponent(id) + "?productId=1");
      if (!data || data.id == null) throw new Error("内容不存在");
      const drama = itemToDrama({
        id: data.id,
        contentType: "drama",
        title: data.title,
        coverUrl: data.coverUrl,
        description: data.description,
        episodeCount: data.episodeCount,
        rating: data.rating,
        viewCount: data.heatCount || data.viewCount,
        completed: data.completed,
      });
      if (!drama) throw new Error("内容不存在");

      // 1.0.9: 不再串行请求第一集视频只为封面（阻塞 detail->播放）；
      // 集数据自带封面字段则直接用，否则宿主 coverAddress 失败回退时再取。
      try {
        const eps0 = Array.isArray(data.episodes) ? data.episodes : [];
        for (let i = 0; i < eps0.length; i++) {
          const ec = eps0[i] && (eps0[i].coverUrl || eps0[i].cover || eps0[i].thumbnail);
          if (ec) { const c = coverOf(ec); if (c) { drama.cover = c; break; } }
        }
      } catch (e) { /* keep drama cover */ }

      const chapters = [];
      const eps = Array.isArray(data.episodes) ? data.episodes.slice() : [];
      eps.sort(function (a, b) { return (Number(a.episodeNo) || 0) - (Number(b.episodeNo) || 0); });
      const seenEp = {};
      for (let i = 0; i < eps.length; i++) {
        const ep = eps[i];
        const no = Number(ep.episodeNo) || i + 1;
        if (seenEp[no]) continue;
        seenEp[no] = 1;
        chapters.push({
          id: host.chapterId(sourceId, String(no)),
          source: host.source,
          title: ep.title || "第 " + no + " 集",
          currentEpisode: no,
          referer: "https://2048ai.vip/",
          // stash play url in pageUrl for resolveMedia
          pageUrl: bestRawUrl(ep, ep.videoUrl) ? toPlayUrl(bestRawUrl(ep, ep.videoUrl)) : "",
        });
        // 1.0.9: 只预缓存前3集；其余集 chapter.pageUrl 已存地址，resolve 直建 plan 无请求
        if (bestRawUrl(ep, ep.videoUrl) && chapters.length <= 3) cachePlan("drama", id, no, buildPlanFrom(ep, ep.videoUrl));
      }
      if (chapters.length === 0) {
        const total = Number(data.episodeCount) || 1;
        for (let n = 1; n <= total; n++) {
          chapters.push({
            id: host.chapterId(sourceId, String(n)),
            source: host.source,
            title: "第 " + n + " 集",
            currentEpisode: n,
            referer: "https://2048ai.vip/",
          });
        }
      }
      if (chapters.length && !drama.totalEpisode) drama.totalEpisode = chapters.length;
      return { drama: drama, chapters: chapters };
    }

    // single video
    const data = getJson("/videos/" + encodeURIComponent(id));
    if (!data || data.id == null) throw new Error("内容不存在");
    const drama = itemToDrama({
      id: data.id,
      contentType: "video",
      title: data.title,
      coverUrl: data.coverUrl,
      description: data.description,
      episodeCount: 1,
      rating: data.rating,
      viewCount: data.viewCount,
      categoryName: data.categoryName,
    });
    if (!drama) throw new Error("内容不存在");
    const playUrl = bestRawUrl(data, data.videoUrl) ? toPlayUrl(bestRawUrl(data, data.videoUrl)) : "";
    if (bestRawUrl(data, data.videoUrl)) cachePlan("video", id, 1, buildPlanFrom(data, data.videoUrl));
    const chapters = [
      {
        id: host.chapterId(sourceId, "1"),
        source: host.source,
        title: "正片",
        currentEpisode: 1,
        referer: "https://2048ai.vip/",
        pageUrl: playUrl,
      },
    ];
    return { drama: drama, chapters: chapters };
  },

  resolveMedia: function (task) {
    const chapter = task && task.chapter;
    let sourceId = "";
    if (task && task.dramaId) {
      const parts = String(task.dramaId).split(":");
      // dramaId format: module:type:id  or module:id
      if (parts.length >= 3) sourceId = parts[1] + ":" + parts[2];
      else sourceId = parts[parts.length - 1];
    }
    // 1.0.11: 宿主 task.index 是 chapters 的 0 基下标，不是集号；
    // 旧版拿它覆盖集号，无 pageUrl 时会串到上一集。集号以
    // chapter.currentEpisode 为准，其次 chapter.id 尾段，
    // 最后才用 index+1 兜底。
    let ep = 1;
    if (chapter && chapter.currentEpisode != null) {
      ep = parseInt(chapter.currentEpisode, 10) || 1;
    } else if (chapter && chapter.id) {
      const p = String(chapter.id).split(":");
      ep = parseInt(p[p.length - 1], 10) || 1;
    } else if (task && task.index != null) {
      ep = (parseInt(task.index, 10) || 0) + 1;
    }

    let type = "video";
    let id = sourceId;
    const colon = sourceId.indexOf(":");
    if (colon > 0) {
      type = sourceId.slice(0, colon);
      id = sourceId.slice(colon + 1);
    }
    markSeen(sourceId);

    // 1.0.9: chapter.pageUrl 优先——直建 plan 零请求零探活；
    // 缓存 plan 次之（免 cacheGet+JSON 解析的常路开销也省了）
    if (chapter && chapter.pageUrl && (/\.m3u8/i.test(chapter.pageUrl) || chapter.pageUrl.indexOf("decode/by/path") >= 0)) {
      return buildPlan(chapter.pageUrl);
    }
    if (id) {
      const cached = cachedPlan(type, id, ep);
      if (cached) return probePlan(cached);
    }

    if (!sourceId) throw new Error("缺少作品 ID");

    if (type === "drama") {
      const data = getJson("/short-dramas/" + encodeURIComponent(id) + "?productId=1");
      const eps = (data && data.episodes) || [];
      let raw = "";
      for (let i = 0; i < eps.length; i++) {
        const no = Number(eps[i].episodeNo) || i + 1;
        // 1.0.9: 只预缓存当前+下2集，避免几十次 cacheSet 串行阻塞
        if (bestRawUrl(eps[i], eps[i].videoUrl) && no >= ep && no <= ep + 2) cachePlan("drama", id, no, buildPlanFrom(eps[i], eps[i].videoUrl));
        if (no === ep) raw = bestRawUrl(eps[i], eps[i].videoUrl);
      }
      if (!raw && eps[ep - 1]) raw = bestRawUrl(eps[ep - 1], eps[ep - 1].videoUrl);
      if (!raw) throw new Error("未找到第 " + ep + " 集播放地址");
      return buildPlan(raw);
    }

    const data = getJson("/videos/" + encodeURIComponent(id));
    if (!data || !bestRawUrl(data, data.videoUrl)) throw new Error("未找到播放地址");
    const plan = buildPlanFrom(data, data.videoUrl);
    cachePlan("video", id, 1, plan);
    return plan;
  },
};
