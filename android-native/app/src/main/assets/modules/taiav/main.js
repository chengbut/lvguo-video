// Taiav 内容源插件
// 数据来源：https://taiav.com 服务端渲染页面 + /api/getmovie 取流接口
// 站点语言路径固定使用简体中文 /cn
//
// 版本：1.1.4
//
// 1.1.4 变更（适配绿果 App 宿主，播放行为同 1.1.3）
//  - 对照宿主 ModuleManifest/ModuleModels/ModuleProvider 对齐返回字段：
//    列表/详情补 totalEpisode，章节补 sourceId/referer/mediaType，
//    榜单补 warning 空串，元数据补丁补 sourceId/totalEpisode。
//  - resolveMedia 补 quality + 单条 variants（与主线同一地址、同一
//    referer/时长，finishMedia 返回后再按其校验过的地址回填，
//    不伪造镜像备线、不改取流地址），宿主清晰度/恢复链可直接读。
//  - manifest hosts 补同族通配（*.taiav.com / *.louloufans.net /
//    *.snmovie.com），宿主 host.fetch 校验封面/CDN 子域不再误拦。
//  - 能力声明与实际导出一一对应（search/suggestions/rankings/cover/
//    metadata/catalogState）；不虚报 seasons/danmaku/account 等
//    未实现能力，避免宿主按能力亮出无效入口。
//  - 日志不再记录播放地址。
//
// 1.1.3 变更（安全提速，播放行为同 1.1.2）
//  - 取流接口与播放列表改走 host.fetch 直连单通道，不再 fetchText 失败后
//    再 host.fetch 的双请求串行；短超时先行、失败以长超时重试一次。
//  - 播放列表按绝对地址直连 CDN 取时长（原版 pathOf 剥掉域名回主站取，
//    多绕一圈还可能 404 白等）；取到的精确时长写入详情缓存，
//    再次播放直接用缓存时长、跳过播放列表请求。地址本身不缓存。
//  - extraMetadata 先用详情缓存，不再有缓存也回源；详情缓存 10→30 分钟。
//  - 页面请求去掉第二轮 fetchText+fetch 重复：fetchText 一次，
//    host.fetch 短超时一次、网络/5xx 失败长超时重试一次，4xx 不重试。
//  - 不动：type=1280、主站优先、referer、无 variants、无地址缓存、
//    主站全败才镜像兜底。
//
// 1.1.2 变更（保守回退版）
//  - 1.1.1 的激进改动（type=1920 试探并持久化、镜像域名切换并改 referer、
//    超时 25s→8s/6s、伪造 CDN 镜像 variants、resolve 地址缓存、域名学习）
//    导致不能播，全部撤销，恢复 1.1.0 原版行为：type=1280、louloufans 主站、
//    25 秒超时、原版取流与 durationMs。
//  - 只保留一项安全兜底：主站请求彻底失败（原版两轮重试全败）后，才用
//    taiav.com 镜像再试一次；主站能通时行为与 1.1.0 完全一致，不改 referer、
//    不持久化任何状态。
//
// 1.1.0 变更
//  - 修 warning 语义：App 侧 module_script.go:229 把非空 warning 直接当成本页失败，
//    原实现在最后一页与搜索无结果时会返回非空 warning → 显示「暂时无法加载」。
//    改为空 warning + 空 items + hasMore=false。
//  - 内置宿主兼容层：缺失 fetch/fetchText/log/dramaId/chapterId/finishMedia/cacheGet/cacheSet
//    时补安全默认值，避免换 App 版本后整链路抛 host.xxx is not a function。
//  - 解析层抗改版：卡片 class 名、data-id 属性名、标题/封面来源全部多候选回退；
//    最外层再加一层「按 /movie/<id> 链接反查条目」的结构无关兜底。
//  - 列表页与搜索结果加 15 分钟缓存，翻页回看不再回源。
//  - 取流补 durationMs（从 m3u8 的 #EXTINF 累加），恢复进度条与下一集预取。
//  - 取流接口的播放地址字段多候选（m3u8 / url / play_url）。
//
// 1.0.0 初始版本

const siteBaseUrl = "https://louloufans.net";
const webLang = "/cn";
const mediaScheme = "taiav://";
const tagPrefix = "tag:";
const categoryPrefix = "category:";
const hotsCategory = "hots";
const newsCategory = "news";
const detailTtlMs = 30 * 60 * 1000;
const categoryTtlMs = 6 * 60 * 60 * 1000;
const pageSize = 15;
const maxTagCategories = 54;
const hdType = "1280";
const userAgent =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

// 站点固定分区（与 /discover 页面的“大分类”一致）
const bigCategories = ["国产AV", "无码", "有码", "网红主播"];
const fixedCategories = [
  { id: hotsCategory, name: "热门榜单" },
  { id: newsCategory, name: "最新更新" },
];
const rankingBoards = {
  "taiav-week": { key: "week", name: "一周热门", label: "周榜" },
  "taiav-month": { key: "month", name: "月度热门", label: "月榜" },
  "taiav-year": { key: "year", name: "年度热门", label: "年榜" },
};
const groupNames = { week: "一周热门", month: "月度热门", year: "年度热门" };

/* =========================================================================
 * v1.1.0 宿主兼容层
 *
 * 模块依赖的宿主能力：
 *   必需：source / dramaId / chapterId / finishMedia / cacheGet / cacheSet
 *   可选：fetch / fetchText / log
 *
 * 不同 App 版本的 host API 并不完全一致，缺一个函数整条链路就会抛
 * "host.xxx is not a function"（表现为首页「暂时无法加载」或无法播放）。
 * 这里为缺失项补上安全默认值；宿主已有实现时一律以宿主为准。
 *
 * 与红果模块的区别：Taiav 不需要 md5/sha/base64/AES 等密码学能力
 * （取流走标准 HLS，加密交给 mpv），所以兼容层只覆盖上面这些。
 * ========================================================================= */
(function () {
  "use strict";
  if (typeof host === "undefined" || host === null) return;

  const fallbacks = {
    log() {},
    dramaId(id) {
      return String(host.source || "taiav") + ":" + String(id);
    },
    chapterId(id, key) {
      return String(host.source || "taiav") + ":" + String(id) + ":" + String(key);
    },
    finishMedia(media) {
      return media;
    },
    cacheGet() {
      return null;
    },
    cacheSet() {
      return true;
    },
  };

  for (const name of Object.keys(fallbacks)) {
    try {
      if (typeof host[name] !== "function") host[name] = fallbacks[name];
    } catch (error) {
      /* 宿主对象不可写时忽略：后续调用会给出更明确的报错 */
    }
  }

  // 宿主若没有 source，提供一个默认值，避免 dramaId/chapterId 产出 undefined
  try {
    if (typeof host.source !== "string" || host.source === "") host.source = "taiav";
  } catch (error) {
    /* 忽略 */
  }
})();

// ---------------------------------------------------------------------------
// 基础工具
// ---------------------------------------------------------------------------

function isRecord(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function message(error) {
  if (error === null || error === undefined) return "";
  if (typeof error === "string") return error;
  return String(error.message || error);
}

function firstNonEmpty() {
  for (let index = 0; index < arguments.length; index++) {
    const value = arguments[index];
    if (value !== null && value !== undefined && String(value).trim() !== "") {
      return String(value).trim();
    }
  }
  return "";
}

function cacheRead(key) {
  try {
    const raw = host.cacheGet(key);
    if (raw === null || raw === undefined || raw === "") return null;
    return JSON.parse(raw);
  } catch (error) {
    return null;
  }
}

function cacheWrite(key, value, ttlMs) {
  try {
    host.cacheSet(key, JSON.stringify(value), ttlMs);
  } catch (error) {}
}

/* v1.1.0 页面级缓存
 *
 * 列表页/详情页的解析结果直接缓存，避免翻页回看时反复回源。
 * TTL 较短（10~30 分钟），既能扛住反复滑动，又能在站点更新后较快刷新。
 */
const listTtlMs = 15 * 60 * 1000;

function cacheKeyOf(prefix, ...parts) {
  return prefix + ":" + parts.join(":");
}

function decodeEntities(text) {
  if (typeof text !== "string" || text.indexOf("&") < 0) return text || "";
  return text
    .replace(/&#(\d+);/g, (all, code) => String.fromCharCode(parseInt(code, 10)))
    .replace(/&#x([0-9a-fA-F]+);/g, (all, code) => String.fromCharCode(parseInt(code, 16)))
    .replace(/&quot;/g, '"')
    .replace(/&#39;|&apos;/g, "'")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&nbsp;/g, " ")
    .replace(/&amp;/g, "&");
}

/** 从 m3u8 的 #EXTINF 累加总时长（毫秒） */
function playlistDurationMs(playlist) {
  const text = String(playlist || "");
  if (text.indexOf("#EXTINF:") < 0) return 0;
  const pattern = /#EXTINF:([0-9]+(?:\.[0-9]+)?)/g;
  let total = 0;
  let match = pattern.exec(text);
  while (match !== null) {
    total += Number(match[1]);
    match = pattern.exec(text);
  }
  if (!Number.isFinite(total) || total <= 0) return 0;
  return Math.trunc(total * 1000);
}

function absolute(address) {
  const text = String(address || "").trim();
  if (text === "") return "";
  if (/^https?:\/\//i.test(text)) return text;
  if (text.charAt(0) === "/") return siteBaseUrl + text;
  return siteBaseUrl + "/" + text;
}

// 统一取页面文本；fetchText 失败时退回 host.fetch 并显式带上浏览器 UA
// 1.1.3：去掉原版第二轮 fetchText+fetch 的重复串行。fetchText 只试一次，
// host.fetch 以短超时先行，网络错误/429/5xx 才以长超时重试一次，
// 其余 4xx 直接失败（重试也不会变好，只会白等）。
// opts.skipFetchText：取流接口/播放列表用，host.fetch 直连单通道，
// 不再先等 fetchText 失败才发真正的请求。
// opts.timeouts：host.fetch 每轮超时（毫秒）数组，轮数即最大尝试次数。
// opts.referer：覆盖默认 referer（播放列表直连 CDN 时带详情页 referer）。
function fetchBodyFrom(base, path, noCache, opts) {
  const options = opts || {};
  const url = /^https?:\/\//i.test(path) ? path : base + path;
  let lastError = null;
  if (options.skipFetchText !== true && typeof host.fetchText === "function") {
    try {
      const response = host.fetchText({ url: url, referer: base + "/", noCache: noCache === true });
      const body = response && typeof response.body === "string" ? response.body : "";
      if (body !== "") return body;
      lastError = new Error("空响应");
    } catch (error) {
      lastError = error;
    }
  }
  if (typeof host.fetch !== "function") {
    throw new Error("Taiav 页面请求失败：" + message(lastError));
  }
  const timeouts = Array.isArray(options.timeouts) && options.timeouts.length > 0 ? options.timeouts : [12000, 25000];
  for (let attempt = 0; attempt < timeouts.length; attempt++) {
    try {
      const response = host.fetch({
        method: "GET",
        url: url,
        headers: {
          "User-Agent": userAgent,
          Accept: "text/html,application/json;q=0.9,*/*;q=0.8",
          "Accept-Language": "zh-CN,zh;q=0.9",
          Referer: options.referer || base + "/",
        },
        anyStatus: true,
        followRedirects: true,
        timeoutMs: timeouts[attempt],
        limit: 8 * 1024 * 1024,
      });
      const body = response && typeof response.body === "string" ? response.body : "";
      if (response && response.status >= 400) {
        lastError = new Error("HTTP " + response.status);
        // 429/5xx 可能自愈，值得重试；其余 4xx 重试无意义
        if (response.status !== 429 && response.status < 500) break;
        continue;
      }
      if (body !== "") return body;
      lastError = new Error("空响应");
    } catch (error) {
      lastError = error;
    }
  }
  throw new Error("Taiav 页面请求失败：" + message(lastError));
}

const mirrorBaseUrl = "https://taiav.com";

// 主站优先且行为同 1.1.0；仅主站重试全败、且为相对路径时，镜像兜底一次
function fetchBody(path, noCache, opts) {
  try {
    return fetchBodyFrom(siteBaseUrl, path, noCache, opts);
  } catch (error) {
    if (/^https?:\/\//i.test(path)) throw error;
    return fetchBodyFrom(mirrorBaseUrl, path, noCache, opts);
  }
}

function parseJsonBody(body, what) {
  try {
    return JSON.parse(body);
  } catch (error) {
    throw new Error(what + "返回的不是接口数据");
  }
}

function notFoundPage(body) {
  return /<title>\s*404/i.test(body) || body.indexOf("頁面未找到") >= 0 || body.indexOf("页面未找到") >= 0;
}

// ---------------------------------------------------------------------------
// 列表页解析
// ---------------------------------------------------------------------------

/* v1.1.0 解析层加固
 *
 * Taiav 用的是服务端渲染的 HTML，解析全靠正则。
 * 站点改版（换 class 名、换属性名、换结构）就会整页解析不出东西，
 * 表现为首页「暂时无法加载」或分类空白。
 *
 * 这里给每个字段都留多候选回退，并在最外层加一层
 * 「按 /movie/<id> 链接反查条目」的结构无关兜底。
 */
function cardChunks(body) {
  // 候选 class 名：站点换样式时仍能命中
  const markers = ['class="movie-card"', "class='movie-card'", "movie-card"];
  let parts = [];
  let markerUsed = "";
  for (const marker of markers) {
    const candidate = body.split(marker);
    if (candidate.length > parts.length) {
      parts = candidate;
      markerUsed = marker;
    }
  }
  const chunks = [];
  for (let index = 1; index < parts.length; index++) {
    const head = parts[index - 1].slice(-600);
    // 仅保留当前卡片自身的开标签，避免把上一张卡片的 data-id 误当成本卡片
    const open = head.slice(Math.max(0, head.lastIndexOf("<div")));
    chunks.push({ head: open, body: parts[index].slice(0, 30000) });
  }
  return { chunks: chunks, marker: markerUsed };
}

/** 结构无关的兜底：直接从页面里找 /movie/<id> 链接重建条目 */
function cardsByMovieLink(body, categoryName) {
  const items = [];
  const seen = new Set();
  const pattern = /href="\/[^"]*\/movie\/([0-9a-fA-F]{16,40})[^"]*"/g;
  let match = pattern.exec(body);
  while (match !== null) {
    const id = match[1];
    if (!seen.has(id)) {
      seen.add(id);
      // 往回找一点，尝试拿到同卡片里的标题与封面
      const window = body.slice(Math.max(0, match.index - 1500), match.index + 3000);
      const title = decodeEntities(
        firstNonEmpty(
          (window.match(/data-full-title="([^"]*)"/) || [])[1],
          (window.match(/<img[^>]*alt="([^"]*)"/) || [])[1],
          id,
        ),
      );
      const cover = absolute(firstNonEmpty((window.match(/<img[^>]*src="([^"]+)"/) || [])[1]));
      items.push({
        id: host.dramaId(id),
        source: host.source,
        sourceId: id,
        title: title,
        name: title,
        cover: cover,
        coverUrl: cover,
        totalEpisode: 1,
        desc: "",
        intro: "",
        tags: categoryName ? [categoryName] : [],
        categoryName: categoryName,
        channelName: "Taiav",
        remark: "",
      });
    }
    match = pattern.exec(body);
  }
  return items;
}

function dramaFromCard(chunk, categoryName) {
  const head = chunk.head || "";
  if (head.indexOf("data-has-link") >= 0 && head.indexOf("data-id") < 0) {
    return null; // 广告位
  }
  // v1.1.0：ID 长度与属性名都做多候选回退（原来只认 24 位十六进制 + data-id）
  let id = firstNonEmpty(
    (head.match(/data-id=\s*['"]?([0-9a-fA-F]{16,40})['"]?/) || [])[1],
    (chunk.body.match(/\/movie\/([0-9a-fA-F]{16,40})/) || [])[1],
    (chunk.body.match(/data-[\w-]*id=['"]?([0-9a-fA-F]{16,40})/) || [])[1],
  );
  if (id === "") return null;
  const title = decodeEntities(
    firstNonEmpty(
      (chunk.body.match(/data-full-title="([^"]*)"/) || [])[1],
      (chunk.body.match(/data-full-title='([^']*)'/) || [])[1],
      (chunk.body.match(/<h5[^>]*>([\s\S]{0,200}?)<\/h5>/) || [])[1],
      (chunk.body.match(/<img[^>]*alt="([^"]*)"/) || [])[1],
      (chunk.body.match(/<img[^>]*alt='([^']*)'/) || [])[1],
      (chunk.body.match(/<title>([^<]*)<\/title>/) || [])[1],
      id,
    ).replace(/<[^>]+>/g, ""),
  );
  const cover = absolute(
    firstNonEmpty(
      (chunk.body.match(/<img[^>]*src="([^"]+)"/) || [])[1],
      (chunk.body.match(/<img[^>]*src='([^']+)'/) || [])[1],
      (chunk.body.match(/data-(?:cover|poster|thumb|image)="([^"]+)"/) || [])[1],
    ),
  );
  const group = firstNonEmpty((head.match(/data-date="(\w+)"/) || [])[1]);
  const kind = decodeEntities(firstNonEmpty((chunk.body.match(/uk-tag uk-type[^>]*>([^<]*)</) || [])[1]));
  const item = {
    id: host.dramaId(id),
    source: host.source,
    sourceId: id,
    title: title,
    name: title,
    cover: cover,
    coverUrl: cover,
    totalEpisode: 1,
    desc: "",
    intro: "",
    tags: categoryName ? [categoryName] : [],
    categoryName: firstNonEmpty(categoryName, groupNames[group], kind),
    channelName: "Taiav",
  };
  if (groupNames[group]) {
    item.remark = groupNames[group];
  } else if (kind !== "") {
    item.remark = kind;
  }
  return item;
}

// scope = "global" 时整页去重（合并多榜单用）；"group" 时每个榜单内部去重（单榜单取值用）
function parseCards(body, categoryName, scope) {
  const seen = new Set();
  const items = [];
  const parsed = cardChunks(body);
  for (const chunk of parsed.chunks) {
    let drama = null;
    try {
      drama = dramaFromCard(chunk, categoryName);
    } catch (error) {
      drama = null;
    }
    if (drama === null) continue;
    drama.group = firstNonEmpty(
      (chunk.head.match(/data-date="(\w+)"/) || [])[1],
      (chunk.head.match(/data-date='(\w+)'/) || [])[1],
    );
    const key = (scope === "group" ? drama.group + "|" : "") + drama.sourceId;
    if (seen.has(key)) continue;
    seen.add(key);
    items.push(drama);
  }
  // v1.1.0：卡片结构完全变了（换 class 名）时，退化为按 /movie/<id> 链接重建，
  // 保证首页不会因为一次改版就整页空白。
  if (items.length === 0) {
    for (const drama of cardsByMovieLink(body, categoryName)) {
      if (seen.has(drama.sourceId)) continue;
      seen.add(drama.sourceId);
      items.push(drama);
    }
  }
  return items;
}

function parseCardsByGroup(body, categoryName) {
  return parseCards(body, categoryName, "group");
}

function lastPageOf(body) {
  const pages = [];
  const pattern = /[?&]page=(\d+)/g;
  let match = pattern.exec(body);
  while (match !== null) {
    const value = parseInt(match[1], 10);
    if (!isNaN(value) && value > 0 && value < 100000) pages.push(value);
    match = pattern.exec(body);
  }
  if (pages.length === 0) return 0;
  return Math.max.apply(null, pages);
}

// ---------------------------------------------------------------------------
// 详情页解析
// ---------------------------------------------------------------------------

function parseVideoObject(body) {
  const index = body.indexOf('"VideoObject"');
  if (index < 0) return null;
  const start = body.lastIndexOf("{", index);
  const end = body.indexOf("}", index);
  if (start < 0 || end < 0) return null;
  try {
    return JSON.parse(body.slice(start, end + 1));
  } catch (error) {
    return null;
  }
}

function durationText(value) {
  const match = /^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$/.exec(String(value || "").trim());
  if (match === null) return "";
  const hours = parseInt(match[1] || "0", 10);
  const minutes = parseInt(match[2] || "0", 10);
  const seconds = parseInt(match[3] || "0", 10);
  const parts = [];
  if (hours > 0) parts.push(hours + "小时");
  if (minutes > 0) parts.push(minutes + "分钟");
  if (hours === 0 && minutes === 0 && seconds > 0) parts.push(seconds + "秒");
  return parts.join("");
}

function parseDetail(body, id) {
  const video = parseVideoObject(body) || {};
  let title = firstNonEmpty(video.name);
  if (title === "") {
    const heading = body.match(/<h1[^>]*>([\s\S]*?)<\/h1>/);
    title = heading ? decodeEntities(heading[1].replace(/<[^>]+>/g, "")).trim() : "";
  }
  let desc = firstNonEmpty(video.description);
  if (desc === "") {
    const paragraph = body.match(/<p class="uk-margin-small-top">([\s\S]*?)<\/p>/);
    desc = paragraph ? decodeEntities(paragraph[1].replace(/<[^>]+>/g, "")).trim() : "";
  }
  desc = desc.replace(/video\s*info\s*source:[\s\S]*$/i, "").trim();
  const cover = absolute(firstNonEmpty(video.thumbnailUrl));
  const tags = [];
  const tagPattern = /href="\/[a-z]{2}\/tag\/([^"]+)"/g;
  let match = tagPattern.exec(body);
  while (match !== null) {
    let name = match[1];
    try {
      name = decodeURIComponent(name);
    } catch (error) {}
    name = decodeEntities(name).trim();
    if (name !== "" && tags.indexOf(name) < 0) tags.push(name);
    match = tagPattern.exec(body);
  }
  const onlineDate = firstNonEmpty(video.uploadDate);
  const time = firstNonEmpty((body.match(/<span class="time">([^<]*)<\/span>/) || [])[1]);
  return {
    title: firstNonEmpty(title, id),
    desc: desc,
    cover: cover,
    tags: tags,
    onlineDate: onlineDate,
    duration: durationText(video.duration),
    time: time,
  };
}

function normalizeId(value) {
  let text = String(value === null || value === undefined ? "" : value).trim();
  if (text.indexOf(mediaScheme) === 0) text = text.slice(mediaScheme.length);
  const movie = text.match(/\/movie\/([0-9a-fA-F]{24})/);
  if (movie !== null) return movie[1];
  const direct = text.match(/^([0-9a-fA-F]{24})$/);
  if (direct !== null) return direct[1];
  return "";
}

// ---------------------------------------------------------------------------
// 分类
// ---------------------------------------------------------------------------

function discoverTags() {
  const cached = cacheRead("categories");
  if (Array.isArray(cached) && cached.length > 0) return cached;
  const body = fetchBody(webLang + "/discover");
  const groups = body.split(/<h3[^>]*>/);
  const items = [];
  const seen = new Set();
  for (let index = 1; index < groups.length; index++) {
    const block = groups[index];
    const heading = (block.match(/^([^<]*)<\/h3>/) || [])[1] || "";
    const name = decodeEntities(heading).trim();
    if (name === "" || name === "女優" || name === "更多" || name === "大分类") continue;
    const pattern = /href="\/[a-z]{2}\/tag\/([^"]+)"/g;
    let match = pattern.exec(block);
    while (match !== null) {
      let tag = match[1];
      try {
        tag = decodeURIComponent(tag);
      } catch (error) {}
      tag = decodeEntities(tag).trim();
      if (tag !== "" && !seen.has(tag)) {
        seen.add(tag);
        items.push({ id: tagPrefix + tag, name: tag });
      }
      match = pattern.exec(block);
    }
  }
  if (items.length === 0) throw new Error("Taiav 分类标签为空");
  const trimmed = items.slice(0, maxTagCategories);
  cacheWrite("categories", trimmed, categoryTtlMs);
  return trimmed;
}

function categories(force) {
  const base = fixedCategories.concat(bigCategories.map((name) => ({ id: categoryPrefix + name, name: name })));
  if (force === true) {
    try {
      cacheWrite("categories", null, 0);
    } catch (error) {}
  }
  let tags;
  try {
    tags = discoverTags();
  } catch (error) {
    host.log("taiav.categories.failed " + JSON.stringify({ error: message(error) }));
    return { items: base, incomplete: true };
  }
  return base.concat(tags);
}

function validCategory(category) {
  const key = String(category === null || category === undefined ? "" : category);
  if (key === "" || key === hotsCategory || key === newsCategory) return true;
  if (key.indexOf(categoryPrefix) === 0) {
    return bigCategories.indexOf(key.slice(categoryPrefix.length)) >= 0;
  }
  if (key.indexOf(tagPrefix) === 0) return key.length > tagPrefix.length;
  return false;
}

// ---------------------------------------------------------------------------
// 目录（首页 / 分类 / 标签）
// ---------------------------------------------------------------------------

function catalogPath(page, category) {
  if (category === "" || category === newsCategory) {
    return { path: "/news?page=" + page, name: "最新更新", paged: true };
  }
  if (category === hotsCategory) {
    return { path: "/hots", name: "热门", paged: false };
  }
  if (category.indexOf(categoryPrefix) === 0) {
    const name = category.slice(categoryPrefix.length);
    if (bigCategories.indexOf(name) < 0) throw new Error("未知的 Taiav 分类");
    return { path: "/category/" + encodeURIComponent(name) + "?page=" + page, name: name, paged: true };
  }
  if (category.indexOf(tagPrefix) === 0) {
    const name = category.slice(tagPrefix.length);
    if (name === "") throw new Error("空的 Taiav 标签");
    return { path: "/tag/" + encodeURIComponent(name) + "?page=" + page, name: name, paged: true };
  }
  throw new Error("未知的 Taiav 分类");
}

function catalogPage(page, category) {
  let current = Math.max(1, parseInt(page, 10) || 1);
  const key = typeof category === "string" ? category : "";
  const target = catalogPath(current, key);
  // v1.1.0：先查缓存，翻页回看不再回源
  const cacheKey = cacheKeyOf("catalog", key, current);
  const cached = cacheRead(cacheKey);
  if (cached && Array.isArray(cached.items)) {
    return { items: cached.items, hasMore: cached.hasMore === true, warning: "" };
  }
  const body = fetchBody(webLang + target.path);
  if (notFoundPage(body)) {
    if (current === 1) throw new Error("Taiav 分类不存在：" + target.name);
    // v1.1.0：App 侧 module_script.go:229 把非空 warning 直接当成本页失败，
    // 所以「没有更多内容」不能放在 warning 里，只能用空 items + hasMore=false 表达。
    return { items: [], hasMore: false, warning: "" };
  }
  let items;
  if (!target.paged) {
    items = parseCardsByGroup(body, target.name);
  } else {
    items = parseCards(body, target.name);
  }
  const lastPage = target.paged ? lastPageOf(body) : 0;
  // v1.1.0：解析不出条目时不要谎报「还有更多」，
  // 否则 App 会一直翻页翻到空页。
  const hasMore = target.paged && items.length > 0 ? lastPage > current : false;
  cacheWrite(cacheKey, { items: items, hasMore: hasMore }, listTtlMs);
  return { items: items, hasMore: hasMore, warning: "" };
}

// ---------------------------------------------------------------------------
// 搜索 / 联想
// ---------------------------------------------------------------------------

function search(page, query) {
  const keyword = String(query === null || query === undefined ? "" : query).trim();
  const current = Math.max(1, parseInt(page, 10) || 1);
  if (keyword === "") return { items: [], hasMore: false, warning: "" };
  const path = webLang + "/search?q=" + encodeURIComponent(keyword) + (current > 1 ? "&page=" + current : "");
  // v1.1.0：搜索结果也缓存
  const cacheKey = cacheKeyOf("search", keyword, current);
  const cached = cacheRead(cacheKey);
  if (cached && Array.isArray(cached.items)) {
    return { items: cached.items, hasMore: cached.hasMore === true, warning: "" };
  }
  const body = fetchBody(path);
  if (notFoundPage(body)) {
    // v1.1.0：同上，非空 warning 会让整次搜索被判失败
    return { items: [], hasMore: false, warning: "" };
  }
  const items = parseCards(body, "搜索");
  const lastPage = lastPageOf(body);
  const hasMore = items.length > 0 ? lastPage > current : false;
  cacheWrite(cacheKey, { items: items, hasMore: hasMore }, listTtlMs);
  return { items: items, hasMore: hasMore, warning: "" };
}

function suggestions(query) {
  const keyword = String(query === null || query === undefined ? "" : query).trim().toLowerCase();
  if (keyword === "") return [];
  let tags = [];
  try {
    tags = discoverTags();
  } catch (error) {
    return [];
  }
  const result = [];
  for (const item of tags) {
    const name = item.name;
    if (name.toLowerCase().indexOf(keyword) >= 0) {
      result.push(name);
      if (result.length >= 10) break;
    }
  }
  return result;
}

// ---------------------------------------------------------------------------
// 详情 / 播放
// ---------------------------------------------------------------------------

function detail(sourceId) {
  const id = normalizeId(sourceId);
  if (id === "") throw new Error("无效的 Taiav 影片 ID");
  const cached = cacheRead("detail:" + id);
  let info = cached;
  if (info === null) {
    const body = fetchBody(webLang + "/movie/" + id);
    if (notFoundPage(body)) throw new Error("Taiav 影片不存在或已下架");
    info = parseDetail(body, id);
    if (info.title === "") throw new Error("Taiav 详情页结构异常");
    cacheWrite("detail:" + id, info, detailTtlMs);
  }
  const drama = {
    id: host.dramaId(id),
    source: host.source,
    sourceId: id,
    title: info.title,
    name: info.title,
    desc: info.desc,
    intro: info.desc,
    cover: info.cover,
    coverUrl: info.cover,
    totalEpisode: 1,
    tags: info.tags || [],
    categoryName: (info.tags || [])[0] || "",
    channelName: "Taiav",
    remark: info.duration || "",
    onlineDate: info.onlineDate || "",
  };
  const chapter = {
    id: host.chapterId(id, id),
    source: host.source,
    sourceId: id,
    title: "正片",
    videoUrl: mediaScheme + id,
    referer: siteBaseUrl + webLang + "/movie/" + id,
    mediaType: "hls",
    currentEpisode: 1,
  };
  return { drama: drama, chapters: [chapter] };
}

function resolveMedia(task) {
  const chapter = (task && task.chapter) || {};
  const raw = String(chapter.videoUrl || "");
  if (raw === "") throw new Error("Taiav 章节不存在");
  if (raw.indexOf(mediaScheme) !== 0) {
    return alignMedia(host.finishMedia({ url: raw, referer: siteBaseUrl + "/" }), siteBaseUrl + "/");
  }
  const id = normalizeId(raw.slice(mediaScheme.length));
  if (id === "") throw new Error("Taiav 章节 ID 无效");
  const referer = siteBaseUrl + webLang + "/movie/" + id;
  // 1.1.3：取流接口 host.fetch 直连单通道，8 秒短超时先行、
  // 失败 20 秒重试一次；不再先等 fetchText 失败才发请求。
  const body = fetchBody("/api/getmovie?type=" + hdType + "&id=" + encodeURIComponent(id), true, {
    skipFetchText: true,
    timeouts: [8000, 20000],
  });
  let result;
  try {
    result = parseJsonBody(body, "Taiav 播放接口");
  } catch (error) {
    if (notFoundPage(body)) throw new Error("Taiav 播放接口不可用，请稍后重试");
    throw error;
  }
  const address = firstNonEmpty(result && result.m3u8, result && result.url, result && result.play_url);
  if (address === "") {
    const reason = firstNonEmpty(result && result.message);
    throw new Error(reason === "" ? "Taiav 播放接口未返回播放地址" : "Taiav：" + reason);
  }
  const target = absolute(address);
  host.log("taiav.playback.ready " + JSON.stringify({ id: id }));
  // v1.1.0：补 durationMs。
  // 之前没给，App 拿不到时长就没有进度条、也启用不了下一集预取。
  // 时长可以直接从 m3u8 的 #EXTINF 累加得到（Taiav 是标准 HLS）。
  // 1.1.3：详情缓存里有上次取到的精确时长就直接用，跳过播放列表请求；
  // 否则按绝对地址直连 CDN 单次短超时取（原版剥域名回主站取多绕一圈），
  // 取到后写入详情缓存。播放地址本身不缓存，每次都重新取流。
  let durationMs = 0;
  const cachedDetail = cacheRead("detail:" + id);
  if (cachedDetail && Number(cachedDetail.durationMs) > 0) {
    durationMs = Number(cachedDetail.durationMs);
  } else {
    try {
      const playlist = fetchBody(target, true, {
        skipFetchText: true,
        timeouts: [5000],
        referer: referer,
      });
      durationMs = playlistDurationMs(playlist);
      if (durationMs > 0 && cachedDetail) {
        cachedDetail.durationMs = durationMs;
        cacheWrite("detail:" + id, cachedDetail, detailTtlMs);
      }
    } catch (error) {
      // 拉不到播放列表不算失败，App 侧 finishMedia 自己也会再拉一次并算时长
      durationMs = 0;
    }
  }
  const media = { url: target, referer: referer };
  if (durationMs > 0) media.durationMs = durationMs;
  return alignMedia(host.finishMedia(media), referer);
}

// 1.1.4：按宿主 MediaPlan 形状补 quality/variants。
// type=1280 为源站最高可用档（1280 宽 ≈ 720P），如实标注 720，
// 不虚报更高档。variants 只给与主线完全相同的一条（地址取
// finishMedia 校验/重定向后的最终地址），宿主恢复链切线也只会
// 切回同一地址，不重蹈 1.1.1 伪造镜像备线播几秒的覆辙。
function alignMedia(finished, referer) {
  const media = isRecord(finished) ? finished : {};
  const url = firstNonEmpty(media.url);
  if (url === "") return media;
  const quality = 720;
  const durationMs = Number(media.durationMs) > 0 ? Math.trunc(Number(media.durationMs)) : 0;
  media.quality = quality;
  if (durationMs > 0) media.durationMs = durationMs;
  media.referer = firstNonEmpty(media.referer, referer);
  media.credentials = { referer: media.referer, userAgent: userAgent };
  const variant = {
    quality: quality,
    url: url,
    referer: media.referer,
    credentials: { referer: media.referer, userAgent: userAgent },
  };
  if (durationMs > 0) variant.durationMs = durationMs;
  media.variants = [variant];
  return media;
}

// ---------------------------------------------------------------------------
// 榜单
// ---------------------------------------------------------------------------

function rankingPage(boardId, page) {
  const board = rankingBoards[boardId];
  if (!board) throw new Error("未知的 Taiav 榜单");
  const current = Math.max(1, parseInt(page, 10) || 1);
  if (current > 1) return { items: [], hasMore: false, warning: "" };
  const body = fetchBody(webLang + "/hots");
  if (notFoundPage(body)) throw new Error("Taiav 热门榜单不可用");
  const all = parseCardsByGroup(body, "热门");
  const picked = all.filter((drama) => drama.group === board.key);
  if (picked.length === 0) throw new Error("Taiav 榜单未返回任何影片");
  const items = picked.map((drama, index) => {
    const item = { rank: index + 1, drama: drama };
    item.metric = board.label;
    return item;
  });
  return { items: items, hasMore: false, warning: "", updatedText: "每日更新" };
}

// ---------------------------------------------------------------------------
// 封面 / 补充元数据 / 目录状态
// ---------------------------------------------------------------------------

function coverAddress(drama, id) {
  if (drama && typeof drama.coverUrl === "string" && drama.coverUrl !== "") return absolute(drama.coverUrl);
  if (drama && typeof drama.cover === "string" && drama.cover !== "") return absolute(drama.cover);
  const key = normalizeId(id);
  if (key === "") return "";
  const cached = cacheRead("detail:" + key);
  if (cached !== null && cached.cover) return absolute(cached.cover);
  return "";
}

function needsExtraMetadata(drama) {
  if (!isRecord(drama)) return false;
  return !drama.desc || !drama.onlineDate;
}

function extraMetadata(drama, id) {
  const key = normalizeId(id) || normalizeId(drama && drama.sourceId);
  if (key === "") return null;
  // 1.1.3：详情缓存够用就直接拼 patch，不再有缓存也回源串行等一页
  const cached = cacheRead("detail:" + key);
  if (cached && (cached.desc || cached.onlineDate)) {
    return metadataPatch(key, cached);
  }
  try {
    const body = fetchBody(webLang + "/movie/" + key);
    if (notFoundPage(body)) return null;
    const info = parseDetail(body, key);
    // 保留已缓存的精确时长，避免覆盖掉 resolve 写入的 durationMs
    if (cached && Number(cached.durationMs) > 0) info.durationMs = cached.durationMs;
    cacheWrite("detail:" + key, info, detailTtlMs);
    return metadataPatch(key, info);
  } catch (error) {
    host.log("taiav.metadata.failed " + JSON.stringify({ id: key, error: message(error) }));
    return null;
  }
}

function metadataPatch(key, info) {
  const patch = { id: host.dramaId(key), source: host.source, sourceId: key, totalEpisode: 1 };
  if (info.desc) {
    patch.desc = info.desc;
    patch.intro = info.desc;
  }
  if (info.onlineDate) patch.onlineDate = info.onlineDate;
  if (info.cover) {
    patch.cover = info.cover;
    patch.coverUrl = info.cover;
  }
  if (info.tags && info.tags.length > 0) {
    patch.tags = info.tags;
    patch.categoryName = info.tags[0];
  }
  if (info.duration) patch.remark = info.duration;
  return patch;
}

function catalogState() {
  return { version: 1, adapter: "taiav", updatedAt: new Date().toISOString() };
}

function restoreCatalogState(raw) {
  return null;
}

module.exports = {
  categories: categories,
  validCategory: validCategory,
  catalogPage: catalogPage,
  search: search,
  detail: detail,
  resolveMedia: resolveMedia,
  suggestions: suggestions,
  rankingPage: rankingPage,
  coverAddress: coverAddress,
  needsExtraMetadata: needsExtraMetadata,
  extraMetadata: extraMetadata,
  catalogState: catalogState,
  restoreCatalogState: restoreCatalogState,
};
