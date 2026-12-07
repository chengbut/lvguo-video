# 绿果视频 2.2.22 修复报告

日期：2026-12-07。范围：A 同步丢本地历史/收藏的数据丢失修复 + B 双向同步的宿主侧 + C updatedAt 口径 + D 双向同步约定 + E 头像字段别名兜底（补充项）。
只改代码，不推送、不打包、不做静态自查（由总理大主管复查）；版本号未动。

改动文件（4 个代码/文档文件 + 本报告；无新增 Swift 文件，project.pbxproj 未动）：

| 文件 | 组 |
| --- | --- |
| `ios-native/LvguoNative/Data/Stores.swift` | A1、A2、C1、toSyncJSON（B1 载荷） |
| `ios-native/LvguoNative/Modules/ModuleProvider.swift` | B1、E |
| `ios-native/LvguoNative/Views/MineView.swift` | B2 |
| `module-profile-spec.md` | D、E |

---

## A. 截断修复（数据丢失根因，必须修）

### A1. mergeSynced：本地独有条目永不被截断

- 根因（已钉死）：`HistoryStore.mergeSynced`（旧版）把模块返回的 491 条全打上同步时刻、按 updatedAt 倒序排、再 `entries = Array(next.prefix(300))` 截断保存——491 条同步条目全排前面，本地独有的条目全被截掉。模块返回超过 300 条时每次同步都确定性丢本地数据（用户反馈：本地收藏后点「同步历史」，收藏和历史记录都消失）。
- 修法（`Data/Stores.swift`，`mergeSynced`，`capped` helper）：
  - 新增共用截断 helper `private static func capped(_:protectedIds:)`（:634）：总量超上限时，`protected` 里的条目优先保留，其余按 updatedAt 倒序取满；protected 本身超上限时只留最新的上限条。
  - `mergeSynced`：合并时记下本次 payload 实际并入的 dramaId 集合 `mergedIds`；本地独有 = `next` 里 dramaId 不在 `mergedIds` 中的条目，全部进 `protectedIds`；`entries = Self.capped(next, protectedIds:)`。本地独有本身超过 300 时只留最新的 300 条本地独有（helper 内同一口径）。
  - 截断发生时前后各落一行日记（只在 `next.count > limit` 时落行，无截断不打扰）：
    - 截断前：「历史合并截断前：本地独有 N 条、同步条目 M 条，共计 K 条（上限 300）」
    - 截断后：「历史合并截断后：保留本地独有 X 条、保留同步条目 Y 条（上限 300，截掉 Z 条）」
  - 其余合并语义未动：同 dramaId 以同步条目为准；模块没给 favorite 时保留本机旧标记；零进度条目照常并入；`merged > 0` 才落盘。

验收点：本地先收藏一部模块 491 条里没有的剧（或看一部模块没有的剧），再点同步历史——收藏与历史记录都在；日记里出现截断前后两行，保留本地独有数与实际一致。

### A2. favoriteEntry：同一口径

- `favoriteEntry`（`Data/Stores.swift`）旧版 `insert(at: 0)` 后 `prefix(limit)` 直接截尾，与 A1 共用 `capped` helper：新收藏的条目进 `protectedIds`，截断只挤掉最旧的非保护条目，不许把新收藏本身挤掉。
- 已确认：`favoriteEntry` 的唯一调用方是详情页星标（`Views/DramaDetailView.swift:98`，无历史条目时建条）；新条目的 `updatedAt` 默认就是 `Date()`（`StationHistoryEntry.updatedAt` 默认值），排序口径下本来也在最前面，保护是双保险。
- `record()`（进度写入）的 `prefix(limit)` 未动：它是当前条目的进度回写（调用方刚把 updatedAt 置为现在），截掉最旧一条是正确的 LRU 行为，不在本轮范围。

---

## B. 宿主回推（双向同步的宿主侧）

### B1. ModuleProvider.pushHistory

- `Modules/ModuleProvider.swift:319` 新增 `func pushHistory(items: [[String: Any]]) async -> Int?`：
  - `pool.call("accountEntry", ["pushHistory", ["items": items]])`（`pool.call` 签名 `call(_:arguments: [Any])`，`Modules/ModuleRunner.swift:2034`，已核对）。
  - 解包沿用 `accountProfile` 的方式：`{ok,data}` 信封或直接字典都认；`ok == false` 返回 nil；读 `data.accepted`（`data` 缺失时读顶层 `accepted`）；`accepted` 字段缺失或为 null 时按未实现处理，返回 nil；`accepted` 认数字或数字字符串（经 `JSON.dictInt`，`Modules/ModuleModels.swift`），返回 `Int`。
  - 模块未实现/返回错误/未知能力/抛错时一律返回 nil，不抛错。
- 载荷：`StationHistoryEntry.toSyncJSON()`（`Data/Stores.swift:414` 新增，紧挨 `toJSON`）：字段名与拉取格式同名（见 `ModuleHistorySync.entries` 的解析口径），模块可用同一套解析认领——`title`、`dramaId`（复合键）、`sourceId`（`resolvedSourceId`，源内 id）、`coverURL`、`totalEpisodes`、`episodeLabel`、`episodeIndex`（1 基集号，`episodeNumber`）、`positionSeconds`、`durationSeconds`、`updatedAt`（ISO 8601，`AppData.isoString`）、`favorite`（Bool）。`dramaId` 与 `sourceId` 同时给，模块按自己方便的认。

### B2. MineView.invokeSyncHistory：拉完推全量

- `Views/MineView.swift` 的 `invokeSyncHistory`：拉取 + 合并成功后，把合并后的本地全量（`historyStore.entries.map { $0.toSyncJSON() }`）推给模块：
  - 推成功落日记：「历史回推：向模块 X 推送 N 条（接受 M 条）」。
  - 推失败只落日记：「历史回推失败：模块 X（未实现或返回异常），拉取结果不受影响」——不改拉取的提示文案、不弹失败。
  - 拉取本身失败时走原有 `catch`，不推。
  - 拉取成功但 `merged == 0`（模块没返回可并入的条目）时仍推：拉 + 合并这条路走通了就算成功，本地全量推给模块仍有意义。

### B3. 入口覆盖

- 推送只走已有的同步入口：手动「同步历史」按钮与登录页关闭后自动同步都调 `invokeSyncHistory`（`Views/MineView.swift:316` 与 `:447` 两处调用点），两条路都覆盖。
- 未新增任何调试 UI、未新增按钮、未新增开关。

验收点（须模块侧实现后真机验证）：点同步历史后日记里先有拉取行、后有回推行「历史回推：向模块 lvguo 推送 N 条（接受 M 条）」；模块未实现时只有「历史回推失败」一行，同步结果文案不变、无弹窗。

---

## C. updatedAt 口径（双向合并的前提）

### C1. setFavorite 改标记时刷新时间

- `Data/Stores.swift` 的 `setFavorite`：改标记的同时 `entries[index].updatedAt = Date()`。收藏/取消收藏是写操作，必须赢过旧时间，否则双向合并时新旧判错（旧时间的收藏改动会被模块的旧条目盖掉）。

### C2. record()：已核对，不用改

- `record()` 本身不置 `updatedAt`，但两个调用方都在组装条目时刚把 `updatedAt` 置为现在，同一条目对象直接进 `record()`：
  - `Views/DramaDetailView.swift:662`（`entry.updatedAt = Date()`）→ `:681` `historyStore.record(entry)`；
  - `Views/StationFeed.swift:221`（`entry.updatedAt = Date()`）→ `:227` `historyStore.record(entry)`。
- 结论：每次进度写入都带新鲜 updatedAt，C2 无改动；`record()` 未动。

---

## D. 约定写入 module-profile-spec.md

- 新增「双向同步」一节（文末）：
  - D1. 接收通道：`accountEntry("pushHistory", { "items": [...] })`，字段同拉取格式（附完整 JSON 示例与字段表）。
  - D2. 合并规则：按 `dramaId`，`updatedAt` 新的整条赢（进度 + 收藏一起）；宿主每次拉完合并后推全量；模块回 `{ "ok": true, "data": { "accepted": N } }`（无信封直接回 `{ "accepted": N }` 也行）。
  - D3. 模块未实现 pushHistory 时宿主只记日记、继续单向拉，不报错、不弹提示、不改变同步结果文案；宿主不写模块的合并逻辑、不碰模块代码。
- 顺手修正已过时的断言：收藏同步一节「本地独有的条目不动、不删；总量仍受 300 条上限约束」后补「（2.2.22 起：上限只截同步进来的条目，本地独有条目永不被截断——旧版 300 条截断曾在模块一次返回 491 条时把本地独有历史全挤掉）」——旧版代码与这句文档承诺并不一致，本轮修法让代码与文档对上。

---

## E. 头像字段别名兜底（补充项，单列）

- 背景：日记 #74 已证实宿主读取逻辑无误——「账号资料读取：模块 lvguo（已登录，有头像：否）」，模块 status 根本没给 `avatar` 字段；宿主侧 2.2.20 的头像显示本身没问题。用户提醒「头像不显示记得处理」，加一层容错。
- 改动（`Modules/ModuleProvider.swift`，`accountProfile()`，:377）：
  - 除标准 `avatar` 外，另认 `avatarUrl`、`avatar_url`、`headImg`、`headimgurl`，按此顺序取第一个非空字符串。
  - URL 校验与加载逻辑未动：仍要求 http/https 直链，仍是 AsyncImage 直拉，不带鉴权头。
  - 日记行加记用了哪个字段名（只记字段名，不记 URL 值；名字和头像地址绝不进日记的规矩不变）：
    - 无任何头像字段时行文与旧版完全一致：「账号资料读取：模块 lvguo（已登录，有头像：否）」；
    - 用了某字段时追加：「有头像：是（字段：headImg）」；字段给了但地址无效时：「有头像：否（字段：headImg）」——可据此分辨「模块没给」与「给了但地址不可用」。
- 文档（`module-profile-spec.md`）：`avatar` 仍为标准字段，别名只在头像字段表下记一句「别名兜底（2.2.22）：模块没给 `avatar` 时，宿主按顺序另认 `avatarUrl`、`avatar_url`、`headImg`、`headimgurl`，取第一个非空的；`avatar` 仍是标准字段。」

验收点：模块 status 给 `headImg`（或任一别名）时「我的」页顶部出头像，日记行带「（字段：headImg）」；模块什么都不给时行文与旧版一致。

---

## 已证实 vs 未决

**已证实（代码三方对上）：**

- A1 根因：旧版 `mergeSynced` 全量排序 + `prefix(300)`，491 条同步条目全打上同步时刻排前面，本地独有条目确定性被截掉——与用户反馈的现象（收藏 + 历史记录同步后消失）完全一致。
- C2：`record()` 两处调用方都在写入前把 `updatedAt` 置为现在（DramaDetailView:662、StationFeed:221），每次进度写入都带新鲜时间。
- B1 通道：`pool.call("accountEntry", arguments: [Any])` 签名已核对（ModuleRunner:2034）；解包方式与 `accountProfile` 同口径。
- E：#74 日记行证明宿主旧读取逻辑无误、模块没给字段；别名查找只在 `accountProfile` 内，不动加载链路。
- 损坏扫描：三处改动文件（Stores / ModuleProvider / MineView）`guard!`、`)??`、`[a-z0-9]!`、`,!` 零命中。

**未决（须模块侧实现后真机验证，CI 编译不能证明）：**

- B 验收全套：回推接受数（日记「历史回推：向模块 X 推送 N 条（接受 M 条）」）、双向后收藏不再丢、updatedAt 新的赢；模块未实现时只记日记、无弹窗。
- A 验收：本地独有收藏/历史在同步后保留；截断前后两行日记的数字与实际一致；本地独有本身超 300 的极端情形（只留最新 300 条本地独有）无真机样本。
- E 验收：模块给任一别名字段时头像显示 + 日记字段名；模块仍不给字段时行文与旧版一致。
- 本轮未改 `record()` 的截断口径（进度回写截最旧一条是 LRU 行为，见 A2）；用户此前被截掉的本地独有条目无法从宿主侧恢复——模块的 491 条重同步能回来，本地独有的那几条已丢失（除非用户之前在「我的 → 诊断」里做过备份）。

## 未改动 / 显式留白

- 未碰 `module-config/`（不存在，也未新建）；未动版本号；未动 LICENSE；未动 `project.pbxproj`。
- 未改 `record()`（C2 已证实调用方都刷新时间）；未改拉取解析（`ModuleHistorySync.entries`）；未改 `accountEntry(action:)`（仍只调无 payload 的单入口；pushHistory 直接调 `pool.call` 带 payload，不动既有入口）。
- 未写模块侧任何代码、未写模块的合并逻辑；未新增 UI（无按钮、无开关、无调试入口）；推送不写凭据、不读 WebView、不碰登录协议。
- 未动 feed 后台（C1 项）、播放控件修复、季选择器；均不在本轮范围。
