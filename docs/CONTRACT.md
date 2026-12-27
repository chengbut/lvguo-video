# 三端共用契约（统一登记）

- 对外版本号：三端统一 `1.0.0.0` 为起点（2026-12-24 起）；之后各端独立计数、改谁谁递增（只改哪端哪端升，另两端不动，不锁步同号）；每端末位 +1：`1.0.0.1`、`1.0.0.2`……`1.0.0.9`，满 10 进位 `1.0.1.0`，每段 0-9 十进制进位。内部号只增不重置
  （iOS build 244 / 安卓 versionCode 479 / TV 10097），覆盖更新靠内部号。
- iOS 包内 `CFBundleShortVersionString` 按 Apple 三段规范写 `1.0.0`，
  AltStore 源 version 同三段、buildVersion 判新。
- 源模块契约：见 `docs/module-profile-spec.md`；模块清单
  `module-config/modules.json` 路径与直链不变，更新走 catalog_guard。
- 同步/日记/更新检查判新一律认内部构建号，不认对外版本号大小；
  安卓四段版为新纪元，恒高于旧三段版。
- Go 核心已归档 `archive/go-core/`，其模块 manifest/更新协议与
  Swift/Kotlin 两端实现同构，改协议先改本文与 module-profile-spec。

## 模块接口版本 2（宿主适配，iOS build 256 / 手机 1.0.1.14 / TV 1.0.0.20 起）

接口 2 是接口 1 的**超集**，不是另一套协议：宿主同时支持接口版本 1 和 2，
通用实现，不针对任何外部聚合包、不并入任何外部 zip。旧模块（`api: 1`）
继续兼容、行为不变；接口 2 模块走与接口 1 完全相同的加载 / 分类 / 详情 /
取流链，宿主不设额外门控。安卓手机与 TV 共用同一份 Kotlin 契约
（`ModuleManifest.kt` / `ModuleEngine.kt`），与 iOS
（`ModuleManifest.swift` / `ModuleRunner.swift`）口径一致，改一端须同步另一端。

### manifest 声明

- 接口 2 模块在 `manifest.json` 声明 `"api": 2`；其余必填声明与接口 1
  相同（`id` / `name` / `runtime: "js"` / `adult` 等），校验规则不变。
- **容忍解析**：manifest 中宿主不认识的未知字段一律忽略，不拦安装；
  `capabilities` 中宿主未知的能力一律忽略并记一条日记（同模块同组未知
  能力去重、不刷屏），不影响安装与使用。模块演进快于宿主是常态，
  新字段/新能力先出现不该把整个模块拒之门外。
- 报错文案（两端一致）：
  - `api` 缺失或为 0（及负数）：「模块缺少接口版本声明（manifest.api），
    当前应用支持接口版本1和2」；
  - `api` 大于 2：「模块接口版本为X，当前应用支持1和2，请更新应用」
    （X 为模块声明的版本）。

### exports（与接口 1 相同）

模块仍按 `(function(module, exports, host) { <main.js> })` 包装加载，
同步函数、参数/结果走 JSON。核心 exports 与接口 1 同名同义：
`categories`（分类）、`catalogPage`（分类分页）、`search`（搜索）、
`detail`（详情）、`resolveMedia`（取流）等；可选 exports
（`seasons` / `rankingPage` / `danmakuIds` / 账号通道等）同样沿用
接口 1 的形状与语义，接口 2 不改名、不改必填项。模块可额外导出
宿主暂不认识的函数，宿主忽略、不报错。

### host 对象新增字段

宿主向模块暴露的 `host` 对象新增两个只读字段（两端一致）：

- `host.apiVersion = 2`：宿主当前接口版本；
- `host.supportedApiVersions = [1, 2]`：宿主支持的全部接口版本。

模块可据此降级：例如在旧宿主上 `host.apiVersion` 缺失或为 1 时，
只使用接口 1 的能力；在新宿主上可启用接口 2 的可选字段/能力。
其余 `host.*` 函数（fetch / loadState / cache 等）与接口 1 相同。
