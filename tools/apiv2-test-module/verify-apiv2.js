// 离线验证宿主接口版本2适配（node tools/apiv2-test-module/verify-apiv2.js）。
// 1) 读 iOS/安卓源码断言契约常量、报错文案、host shim 字段两端一致；
// 2) 按 validate 语义模拟 api 1/2/3/缺失/0 与未知字段/未知能力容忍；
// 3) 以宿主同款包装加载自造 v2 测试模块并调用核心 exports。
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..", "..");
let fail = 0;
function check(name, cond) {
  console.log((cond ? "PASS " : "FAIL ") + name);
  if (!cond) fail++;
}
const swift = fs.readFileSync(path.join(root,
  "apps/ios/LvguoNative/Modules/ModuleManifest.swift"), "utf8");
const kotlin = fs.readFileSync(path.join(root,
  "apps/android/app/src/main/java/com/lvguo/video/module/ModuleManifest.kt"), "utf8");
const runner = fs.readFileSync(path.join(root,
  "apps/ios/LvguoNative/Modules/ModuleRunner.swift"), "utf8");
const engine = fs.readFileSync(path.join(root,
  "apps/android/app/src/main/java/com/lvguo/video/module/ModuleEngine.kt"), "utf8");
check("iOS apiVersion=2", /static let apiVersion = 2/.test(swift));
check("iOS supported=[1,2]", /supportedApiVersions = \[1, 2\]/.test(swift));
check("安卓 API_VERSION=2", /const val API_VERSION = 2/.test(kotlin));
check("安卓 SUPPORTED=[1,2]", /SUPPORTED_API_VERSIONS = listOf\(1, 2\)/.test(kotlin));
for (const [label, src] of [["iOS", swift], ["安卓", kotlin]]) {
  check(label + " 缺失文案", src.includes("模块缺少接口版本声明（manifest.api），当前应用支持接口版本1和2"));
  check(label + " 超版文案", src.includes("，当前应用支持1和2，请更新应用"));
}
for (const [label, src] of [["iOS shim", runner], ["安卓 shim", engine]]) {
  check(label + " host.apiVersion=2", src.includes("apiVersion: 2,"));
  check(label + " host.supportedApiVersions=[1,2]",
    src.includes("supportedApiVersions: [1, 2],"));
}
// validate 语义模拟（与两端实现同口径）
function validate(m) {
  const api = Number.isInteger(m.api) ? m.api : 0;
  if (api <= 0) throw new Error(
    "模块缺少接口版本声明（manifest.api），当前应用支持接口版本1和2");
  if (![1, 2].includes(api)) throw new Error(
    `模块接口版本为${api}，当前应用支持1和2，请更新应用`);
  return true; // 未知字段/未知能力忽略，不拦装
}
const manifest = JSON.parse(fs.readFileSync(
  path.join(__dirname, "manifest.json"), "utf8"));
check("v2 测试模块 validate 通过（含未知字段/未知能力）",
  validate(manifest) === true);
check("api:1 旧模块兼容", validate({ ...manifest, api: 1 }) === true);
for (const [label, m, frag] of [
  ["api:3 拒绝", { ...manifest, api: 3 }, "模块接口版本为3，当前应用支持1和2，请更新应用"],
  ["api 缺失拒绝", { ...manifest, api: undefined }, "缺少接口版本声明"],
  ["api:0 拒绝", { ...manifest, api: 0 }, "缺少接口版本声明"],
]) {
  let msg = "";
  try { validate(m); } catch (e) { msg = e.message; }
  check(label + "（" + msg + "）", msg.includes(frag));
}
// 宿主同款包装加载并调用 exports
const code = fs.readFileSync(path.join(__dirname, "main.js"), "utf8");
const host = { source: manifest.id, apiVersion: 2, supportedApiVersions: [1, 2] };
const moduleObj = { exports: {} };
new Function("module", "exports", "host", code)(
  moduleObj, moduleObj.exports, host);
const ex = moduleObj.exports;
const cats = ex.categories(false);
check("categories 可调", Array.isArray(cats) && cats[0].id === "all");
check("模块见 host.apiVersion=2", cats[0].host.apiVersion === 2);
check("模块见 supportedApiVersions=[1,2]",
  JSON.stringify(cats[0].host.supportedApiVersions) === "[1,2]");
check("catalogPage 可调", ex.catalogPage(1, "all").items[0].id === "fake1");
check("search 可调", ex.search(1, "假").items.length === 1);
check("detail 可调", ex.detail("fake1").episodes[0].id === "ep1");
check("resolveMedia 可调",
  ex.resolveMedia({}).url.endsWith("fake.m3u8"));
console.log(fail === 0 ? "ALL PASS" : fail + " FAILED");
process.exit(fail === 0 ? 0 : 1);
