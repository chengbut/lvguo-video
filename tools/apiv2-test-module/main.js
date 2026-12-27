// 本地自造接口2测试模块（离线假数据，不联网、不用任何外部包）。
// 验证宿主 v2 适配：api:2 能加载，categories/catalogPage/search/
// detail/resolveMedia 可调，host.apiVersion/supportedApiVersions 可见。
var seenHost = {
  apiVersion: host.apiVersion,
  supportedApiVersions: host.supportedApiVersions
};
exports.categories = function (force) {
  return [{ id: "all", name: "全部", host: seenHost }];
};
exports.catalogPage = function (page, category, options) {
  return {
    items: [{ id: "fake1", title: "假剧一", cover: "" }],
    hasMore: false
  };
};
exports.search = function (page, query) {
  return { items: [{ id: "fake1", title: "假剧一" }], hasMore: false };
};
exports.detail = function (sourceId) {
  return {
    id: String(sourceId || "fake1"),
    title: "假剧一",
    episodes: [{ id: "ep1", name: "第1集" }],
    host: seenHost
  };
};
exports.resolveMedia = function (task) {
  return { url: "https://example.invalid/fake.m3u8", host: seenHost };
};
