# 2.2.11 修复报告

取材：2.2.10 真机日记 #22–#27（全文 `~/workspace/goals/ipa/hidden_files/diary-bodies/issue-22.txt` ~ `issue-27.txt`）。只改本地，未推送、未改版本号。改动文件 2 个：`Player/PlaybackEngine.swift`、`Views/StationFeed.swift`。

---

## 问题一定性

### 1. 两次重取址为何同秒回包且地址完全相同（#27，22:26:41.1）

**宿主侧取址路径逐行核实，无缓存。** `onRecover`（PlayerView.swift:1875）→ `recoverRequest`（:1882，序号 ≤3 走 `session.onRefresh`）→ `session.onRefresh`（StationFeed.swift:268）→ `resolveRequest`（:304）→ `provider.resolveMedia`（ModuleProvider.swift:83）→ `pool.call("resolveMedia", …)`（ModuleRunner.swift:2034，`queue.async` 内直接 `invokeSync` 调 JS，无结果缓存、无去重）。`cachedEpisode` 只被 `onSelectEpisode`/`onNext`/`onPrevious` 查（StationFeed.swift:237/250/262），`onRefresh` 从不查。2.2.10 定性「宿主不走缓存」成立。

**同秒三份相同计划是模块侧行为。** 22:26:41.1 同一秒内三行「计划字段审计」（变体×1）：scheduleRecovery 自身取址一次 + 档位两次，三次回包均为 v26 单变体计划、所选地址与死地址完全相同。宿主侧看不到模块内部，无法区分「模块缓存了签名地址」与「模块按集确定性签名」——但可观测事实是：短窗内连续三次取址回同一地址。2.2.10 档位「同地址作废、额度内再取」的假定（下一次会不同）在该模块上不成立，第二次额度在 <1 秒内白烧。

### 2. #24/#25 的 22:14 两次失败页：同一集、同一条链，与 #27 不同根因

**同一集同一链。** 22:13:03.1–22:14:56.6 全程是《修仙五百年，地球才过一个暑假 · 42》（v6，64 秒，单变体计划）的一条连续恢复链：22:13:07.0/11.3/18.4、22:13:32.9/55.8、22:14:05.9/10.3/34.2/48.4 反复「无剩余变体可换」；22:14:04.0 与 22:14:56.6 两次失败页之间链从未中断。不是两集，是同一条链两次落页。

**第一次落页后链继续跑（根因 A：failNow 拦不住在途恢复任务）。** 22:14:04.0 看门狗开火 → 6 次预算耗尽 → failNow（取消 recoveryTask、phase=.failed）；1.9 秒后 22:14:05.9 又出现轮换+重装。代码坐实：`scheduleRecovery` 的任务以 `try? await Task.sleep` 等退避，`try?` 把 cancel 抛出的 CancellationError 吞掉，醒来只查代次（failNow 不改代次）就继续取址重装；`load()` 也把 phase 从 .failed 翻回 .loading。failNow 的取消在该路径上等于没取消。

**链在用户退出后仍活着（根因 B：关停后迟到的失败复活链）。** 用户 22:13:14.2 退出播放页，引擎关停（关停行在后），0.0 秒后 22:13:14.2 即到一条「回环代理打开失败」失败，handleFailure 照旧排恢复，4.2 秒后 22:13:18.4 重装。#27 同构：22:26:51.4 退出关停 → 22:26:51.5 失败到 → 22:26:58.0 重装。代码坐实：`shutdown()` 取消在途任务，但 `handleFailure` 入口只查代次与作废标记，不查 `didShutdown`；关停后新到的内核失败回调（在途打开的 FFmpeg 报错、加载超时）是唯一能进来的口子，关口缺失。复活后的链在已退出的引擎上继续装载、武装看门狗，走到失败页时用户正在看另一集（#27：22:27:20.5 落页时 47 集正常播放，心跳 22:27:22.2 位置 29）。

**22:14:56.6 看门狗在播着的流上开火。** 22:14:48.4 那轮取址换了新主机（v5-gzb，探针 206 MP4），心跳 22:14:51.1 位置 45、22:15:01.2 位置 57，该集播到完并于 22:15:02.6 自动切 43 集；但 8.2 秒后看门狗照旧开火落页。机理：2.2.9 的看门狗证据对齐只读 `softwareControl?.kernelHasRenderedFrame()`（视图层 pixelBuffer）；已退出页面的引擎视图已拆除，`softwareControl` 为空、证据通路失明，解码在流也看不见。日记不带引擎标识，该集「播着」与「开火」分属两个引擎的归因无法 100% 锁死——但无论归属，根因 A+B 修掉后该僵尸链根本不会存在（退出即死），此事件随之消失，故不另设看门狗证据规则。

### 3. #23 的 22:11:27.6（75 秒落页）：推荐流引擎的链跟进了播放页

22:11:22.7 用户已在看新一集（影子接管，首帧 2ms），4.9 秒后 22:11:27.6 看门狗开火判 75 秒——该看门狗不可能属于当页引擎（新装载的看门狗要 8 秒才开火；当页链在 22:11:22.7 已重置，链龄 4.9 秒）。链龄 75 秒倒推链起于约 22:10:10，与推荐流引擎首载（22:10:10.6，v5，71 秒）吻合。代码坐实：`pause()`（PlaybackEngine.swift:4994）只停内核，不取消恢复/重试任务与看门狗；推荐流条目 `onDisappear`（StationFeed.swift:1388 起）在 `showPlayer` 时跳过延迟关停、只 `pause()`——用户进播放页后推荐流引擎的链照跑，75 秒后落失败页（覆盖层在推荐流页上，用户看不见，但日记记为失败页并触发上报）。

### 4. 不修的判断：不提前收尾

#25 实证：同一 v6 地址 403 约 105 秒后于 22:14:48.8 回 206 并播起来——死主机可自行恢复，「继续等也出不来」不成立。故不缩短 75 秒预算、不减 6 次预算、不把「额度用完」改成提前落页。黑屏时长仍由既有预算框住；本轮只修「额度白烧」与「死链复活」两类浪费。

#22 无失败页，两次 403 链均靠换路恢复，无动作。

---

## 改动

### 修复一：重取址同地址不再立即烧第二额度（PlaybackEngine.swift）

- `:5660` 起：取址前后记 `resolveStarted`/`resolveMs`，结果行追加「取址耗时 X 毫秒」（供下轮排查区分模块缓存与真重签）。
- `:5700` 起：同地址时 `return nil`（原 `continue`），落日记「模块本轮无新路，本次不再立即再取，剩余额度留待下一轮」。第 2 次额度保留给下一轮：链的正常轮次本就每轮取址一次，间隔由轮次退避+打开耗时自然拉开，模块轮换签名才有机会落到新地址。触发分类、2 次上限、75 秒预算、20 秒硬超时、代次/作废复核全不动。档位头注释同步改写（原「同地址继续取下一次」已失效）。

### 修复二：关停后迟到的失败不再进恢复链（PlaybackEngine.swift）

- `handleFailure` 入口（:5148）：`loadRetired` 守卫之后加 `didShutdown` 守卫，落日记「恢复链：引擎已关停，失败不再处理」后返回。`shutdown()` 已取消在途任务，此守卫堵的是「关停后新到」的失败回调——#25/#27 复活链的唯一入口。正常装载从不关停，语义不变。

### 修复三：在途恢复任务取消/终局守卫（PlaybackEngine.swift）

- `scheduleRecovery` 任务（:5503）：`try? await Task.sleep` 后加 `guard !Task.isCancelled else { return }`——`try?` 吞 CancellationError 是根因 A 的机理，必须显式查。
- 取址回来后（:5516）：既有代次守卫扩展为 `generation == loadGeneration && !Task.isCancelled && phase != .failed && !didShutdown`。`phase` 只在 `failNow`（:5709，全仓唯一 `phase = .failed`）置位，等于「已落失败页」；`didShutdown` 堵关停后取址回来。
- 档位回来后（:5575）：`guard generation == loadGeneration, !loadRetired` 扩展加 `phase != .failed, !didShutdown`。
- 手动重试 `retryTask`（:5846）：同类口子，取址回来后守卫加 `!Task.isCancelled, !didShutdown`（重试入口自己把 phase 置 .loading，故不查 phase）。

### 修复四：推荐流引擎的链不跟进播放页（StationFeed.swift + PlaybackEngine.swift）

- StationFeed.swift `onDisappear`（:1420）：`engine.pause()` 之后、`guard !showPlayer` 之前，`if showPlayer, engine.phase == .loading { engine.retireCurrentLoad(reason: "打开播放页") }`。只限加载中（链可能活着、首帧未到）：已在播的装载链已闲置，照旧只暂停、回来即时续播，不改正常回路。影子已接时 `releaseShadow` 已作废过（幂等）。滚动回收仍走下面 2 秒延迟关停。
- PlaybackEngine.swift:2293：新增只读口子 `var isCurrentLoadRetired: Bool { loadRetired }`（`loadRetired` 为 private）。
- StationFeed.swift `activateIfNeeded`（:1684）：`started` 且 `phase == .idle || .failed` 的整段重激活条件追加 `|| engine.isCurrentLoadRetired`，并落日记「装载已作废，整段重新激活」。作废的装载绝不 resume（resume 后失败会被静默丢掉）；回来一律整段重来，与失败态既有口径一致。

### 边界总汇（档位/预算/收尾口径）

- 75 秒前台预算（扣后台挂起段）、6 次恢复预算、403 零退避、解码风暴早退、2.2.9 装载作废语义：全不动。
- 重取址档位：触发分类（403 严格口径或回环打开失败）、每链最多 2 次、每次发起前复核代次/作废/75 秒、取址 20 秒硬超时，均不动；唯一改动是同地址时本轮停档（额度留待下一轮），不是提前落页。
- 收尾口径：链耗尽仍走既有 `failNow`（6 次或 75 秒）；失败页后、在途任务取消后、引擎关停后，一律不再重装——三处守卫（任务取消、phase、didShutdown）互为纵深，任一命中即停。
- 推荐流引擎：打开播放页时仅加载中装载作废；已在播装载只暂停，回来即时续播；作废过的装载回来整段重激活。

---

## 六类自查结果（swift_pre_push_check）

改动文件：PlaybackEngine.swift、StationFeed.swift。

1. **类型检查超时类复杂表达式**：过。新增均为简单语句与布尔合取（`generation == … && !Task.isCancelled && …`）；最长表达式是既有形式的日记字符串拼接；`resolveMs` 为显式 `Int(...)`，无泛型推断歧义。
2. **get-only 属性原地赋值**：过。新增只读计算属性 `isCurrentLoadRetired` 无 setter、从未被赋值；其余赋值对象全是既有自有 `var` 与局部量（`resolveStarted`/`resolveMs`）。
3. **MainActor 隔离**：过。未新增并发上下文；任务内守卫与既有同类守卫同隔离；StationFeed 两处均在既有 `onDisappear`/`activateIfNeeded` 函数体内，与周围代码同隔离。
4. **ViewBuilder 闭包内裸赋值**：过。未触碰任何 SwiftUI View 代码（StationFeed 两处均在普通函数体内）。
5. **struct 内闭包 [weak self]**：过。未新增任何闭包；改动的三个任务闭包均位于 class（PlaybackEngine）方法内，既有 `[weak self]` 不变。
6. **首次使用系统 API 签名核对**：过。本轮无首次使用的系统/C API：`Task.isCancelled`（Swift 并发既有）、`Date()`（既有）、`phase`/`didShutdown`/`loadRetired`/`retireCurrentLoad`（本仓既有）。无需查官方文档。

附加核对：新增/改动引用的每个符号已 grep 回定义（`isCurrentLoadRetired` 定义 :2293、调用 2 处；`didShutdown` 定义 :2249、守卫 4 处；`Task.isCancelled` 3 处；`resolveMs`/`resolveStarted` 同函数内配对）；两文件括号平衡：`{}`/`[]` 差 0，`()` 差 1 经逐行定位为 4650 行既有诊断日志字符串插值内嵌闭包的计数器误报（该行未动，非本轮改动）；损坏签名扫描（`guard!`、`)??`、`[a-z0-9]!`、`,!`）无新命中。本机无 Xcode 未真编译，CI 仍是第一道真编译。

## 存疑点

1. **#23 的引擎归属未 100% 锁死**：日记不带引擎标识。75 秒倒推（链起约 22:10:10）与看门狗 4.9 秒不可能属于当页引擎两点，联合指向推荐流引擎；但「推荐流引擎首载 22:10:10.6」与「当页引擎首载 22:10:14.7」只差 4.1 秒，链龄 77 秒 vs 72.9 秒的区分依赖链恰在 75 秒线两侧——若当页链起于 22:10:10.6 而非 22:10:14.7（即当页首载未重置链），则归属反转。修复四对两种归属都成立（当页引擎退出即关停由修复二覆盖；推荐流引擎由修复四覆盖），但 #23 的单点归因保留此不确定性。
2. **22:14:56.6「播着却开火」的引擎归属同上**：日记无法区分「僵尸引擎无视图故证据失明」与「当页引擎证据通路异常」。修复二+三消灭僵尸链这一前置条件；若同现象在当页引擎复现（有视图仍开火），需另查 `kernelHasRenderedFrame` 的层绑定，本轮未动该通路。
3. **模块同地址回包的内因不可见**：宿主无法区分模块缓存与确定性签名；取址耗时已记入日记（毫秒级回包即缓存嫌疑），下轮据耗时分布再定。
4. **档位序号与 recoverRequest 阶梯的耦合**（2.2.10 存疑点 2 遗留）：未变，仍有效。
