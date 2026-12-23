/* 示例源模板：复制后改接口与解析，保留预算/缓存/熔断骨架。
 * 规矩：取流首选零/一请求、备线异构、失败负缓存短、空响应不判下架、
 * 每路预算封顶、429 熔断、字段多候选、真机未验不宣称修好。 */
"use strict";
var TOTAL_BUDGET_MS = 12000;
var NEG_CACHE_MS = 60 * 1000;
function nowMs() { return Date.now(); }
function remaining(deadline) { return Math.max(0, deadline - nowMs()); }
function cacheGet(key) { try { return host.cacheGet(key); } catch (e) { return null; } }
function cacheSet(key, value, ttlMs) { try { host.cacheSet(key, value, ttlMs); } catch (e) {} }
// TODO: 按官方接口实现 categories/search/detail/resolveMedia
// resolveMedia 返回 {url, quality, variants:[{url,quality,label}], backupUrls:[...]}
// 失败抛带原因的 Error，原因要进日记可定位，不要只抛「失败」。
