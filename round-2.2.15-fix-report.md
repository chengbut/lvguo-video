# 2.2.15 修复报告（推荐流影子预开治本）

- 时间：2026-12-06
- 依据：`feed-shadow-never-fires-diagnosis.md`（Q1–Q5）
- 范围：`Views/StationFeed.swift`（A1/A2/A3/B）、`Player/PlaybackEngine.swift`（第 5 项）。未改版本号、未推送。
- 硬约束遵守：75 秒/6 次恢复链上限未动；无任何节流/降级换等待；影子仍是开到首帧即冻结（freezeShadow 原样）、不后台持续解码；父级预取/预热不新增并发硬抢——详情侧靠在途合并消重，+2 装载时刻保留 0.35 秒错峰（错开、非节流）。

---

## A1 影子所有权脱离格子视图（StationFeed.swift）

**新结构**：
- 新增 `FeedShadowBox`（final class, ObservableObject）：按条目持有 `engine` + 全部播放/影子状态（drama/chapters/session/started/resolving/failed、activationGeneration、preheating/preheatTask、shadowEngaged/shadowReady/shadowGeneration/shadowWaitTask、shadowRetryTask/shadowRetryUsedForID）。自格子迁入的方法：attemptActivation、startPreheat（A2 改写）、loadShadowFromCaches、watchShadowFirstFrame、freezeShadow、releaseShadow、cancelShadowRetry、scheduleShadowRetry、logShadowTakeover(since:)、wireEngine、advanceEpisode、effectiveRequest、syncFromHistory。wireEngine 的引擎回调闭包一律 `[weak self]`（盒子持有引擎、引擎持有回调，强引成环会让已销毁盒子永不释放——迁入时新加的必要修正，原格子是 struct 无此问题）。
- 新增 `FeedShadowContext`（provider/detailCache/resolveCache/gate/historyStore/settings 打包，父级构建注入盒子）与 `FeedShadowRegistry`（父级按条目 id get-or-create/销毁盒子；纯类内字典，body 求值期调用安全）。
- FeedCellView 改为渲染/手势层：`@ObservedObject var box` + `@ObservedObject var engine`（自盒子取定），drama/chapters/session/started/activating/resolving/failed 改为盒子状态的转发访问（存储在盒子、格子只读写）；activateIfNeeded 编排留在格子，状态与 attemptActivation 全走盒子。

**生命周期新旧对照**：

| 事件 | 旧（2.2.14） | 新（2.2.15） |
|---|---|---|
| 格子 onDisappear | releaseShadow("条目离场") 全量销毁 + engine.pause + 2 秒后 engine.shutdown | 什么都不拆（仅保留 showPlayer 时 .loading 装载作废，2.2.11 口径）；候选影子休眠保留（引擎/已开流/冻结状态全在），格子重现按 id 收养同一盒子 |
| 成为 +1/+2 候选 | 格子 onAppear/onChange 自发 startPreheat（+2 格子没实例化就没预热） | 父级 syncShadowBoxes 按 activeIndex 发令：noteBecameCandidate + startPreheat（A3） |
| 退出候选面（被滑过/滑回出窗） | 格子 onChange(of: isUpcoming) 落空分支：取消预热 + releaseShadow("已被滑过") | 父级 sync：窗外盒子 dispose（影子按"已被滑过"释放 + 引擎 shutdown）；退到上一条位的盒子走 noteBecameNeighbor 同口径收尾（cancelPreheatForSkip + releaseShadow("已被滑过")） |
| 闸门挂起→恢复 | 格子 onChange(of: gate.suspended) 补预热钩子 | 父级 onChange(of: gate.suspended) 恢复时 syncShadowBoxes 统一重跑（挂起期成为候选、或按"挂起暂缓"释放过的影子在此重预热） |
| 内存警告 | 每格子 onReceive 各自释放自己的影子 | 父级 onReceive 统一释放全部候选影子（reason "内存警告"） |
| 切源/换池 | 视图重建、旧引擎靠 onDisappear 延迟关停兜底 | handleFreshInitialItems 分类分支先 `disposeAll(shadowReason: "切源换池")`（影子释放 + 引擎 shutdown），新池从零建盒 |
| 引擎关停时机 | onDisappear 2 秒延迟（可被重现取消） | 只在盒子 dispose 时（退出保留窗 [-1..+2] / 换池） |

保留窗 = [active-1, active, +1, +2]：上一条盒子保留（滑回续播，与旧版"引擎保留待滑回"同义），窗外即销毁，存活引擎数有界（≤4）。

**验证观察点**：
- 消失：「推荐流影子释放：条目离场」应**绝迹**（该 reason 已无任何调用点）；长停留后滑动应出现「推荐流影子接管：切换即播（等待 X 毫秒）」——#50 那种 49 秒窗口被落点前 0.3 秒"条目离场"杀掉的形态不再出现。
- 出现：视图回收/重建后落点仍能接管（接管行不因格子重建消失）；「推荐流影子释放：已被滑过」只在真正滑过且退出候选面时出现。

## A2 砍预热链（StationFeed.swift）

**(a) FeedDetailCache 在途合并**：新增 `inFlight: [String: Task<...>]`，`detail(for:provider:)` 改为 storage 命中 → 在途命中 await 同一任务 → 否则建任务登记后 await（任务体先 `Task.yield()` 保证登记先行，与 FeedResolveCache.prefetch 同口径）；`prefetch` 增加 inFlight 守门。另加 `peek(_:)` 同步窥视（只读已落地缓存）。效果：父级预取、影子预热、正式激活、预解析四路同 id detail 只发一次模块调用。
**(b) 预热只吃缓存**：盒子 `loadShadowFromCaches` 取代旧「预热借 attemptActivation 走全链」：先确保父级预取在跑（detailCache.prefetch + resolveCache.prefetch，重复发起被合并挡下）→ 等详情落地（await 在途合并的 detail）→ 等地址在途落地（resolveCache.awaitInFlight）→ 变迁守门（被滑过/挂起按 releaseShadow "挂起暂缓"/"代次过期" 同口径清理，与 2.2.14 .deferred 复位同理）→ 组装会话 → `resolveCache.take` 取地址 → 装载 + 等首帧冻结。关键路径只剩组装 + 装载 + 首帧（≈0.3–0.55s）。缓存最终没落地（预取失败/集号不合）：`noteShadowCacheMiss` 摘影子身份 + 记「推荐流预热：《…》详情/地址缓存未落地，本轮不装载（等下轮调度）」，**不**走打开失败释放、不作废装载（从未装载）、不消耗失败重试额度，等下一轮父级调度再试。正式激活路径（attemptActivation 全链 + 自动重试）一字未动——用户真落点时永远有全链兜底。
**(c) 延迟分档**：startPreheat 的 0.35 秒固定延迟只保留给 +2（candidateOffset ≥ 2，错峰装载时刻）；+1 位 delay = 0，成候选即启。

**验证观察点**：
- 「推荐流预热：《…》提前装载待命」应在成为候选后 ~1 秒内出现（旧版常迟到落点之后）；同一条的「推荐流激活开始：拉详情」在接管时应消失（改为接管行）。
- 新行「详情/地址缓存未落地，本轮不装载」只在预取真失败时偶发，不应成常态；若成常态说明预取侧（父级 prefetchNextAndMaybeLoadMore）没跑起来。
- detail 重复调用无法直接在日记计数，间接证据：预热/激活整体变快、模块池争用下降（激活各段耗时回落）。

## A3 父级直接调度 +2（StationFeed.swift）

预热触发点全部从 FeedCellView 移除（onAppear 预热块、onChange(of: isUpcoming) 整段、闸门恢复补预热分支、格子内存警告处理器一并删除）。父级 StationFeedView 新增 `syncShadowBoxes()`：保留窗计算 → 窗外 dispose → 当前条 noteBecameActive → +1/+2 noteBecameCandidate + startPreheat → 上一条 noteBecameNeighbor。调用点：onAppear（首屏建池后）、onChange(of: activeId)、onChange(of: gate.suspended) 恢复、reorderUpcoming 尾（重排后位置对齐）、handleFreshInitialItems 两分支。重复调用幂等（startPreheat 自带 !started/!preheating/!suspended 守门）。+2 盒子由父级直接建（registry.box(for:)），其格子视图是否被 LazyVStack 实例化与预热无关；格子出现时按 id 收养同一盒子渲染其表面。

**验证观察点**：冷启动后应能同时看到两条不同剧目的「推荐流影子预开：首帧就绪」（+1/+2 各一，与 2.2.14 的验证点相同，但这次触发源是父级）；快滑连跳时落点（原 +2）出现接管行而非整段「推荐流激活开始：拉详情」。

## B 旧帧止血——取舍：走 (b)，不用 (a)（StationFeed.swift）

**grep 依据**：`handoffFrame/handoffSourceId/handoffCapturedAt/captureHandoffFrame/handoffCover` 全仓搜索，命中**只在 StationFeed.swift 内**（闸门字段、格子两处渲染分支、captureHandoffFrame 生产者）；播放页切集的末帧/影子走 PlaybackEngine 内部的 kernelPrepareShadow 待命层机制，不读闸门交接帧。故交接帧在推荐流内只服务跨剧切换（流内条目恒为不同剧，末帧无同剧连播收益、只有误导），满足任务书 (b) 的前提，流内直接停用：
- 删除格子两处 handoffCover 渲染分支（打底层 + started 占位层）：冷激活期只显示本条自己的封面（coverURL 原有的第二顺位直接升为唯一取材）。
- 删除 captureHandoffFrame（滑走不再采末帧存闸门，省掉每次滑走的快照开销）、handoffCover 视图、闸门上的 handoffFrame/handoffSourceId/handoffCapturedAt 三字段。
- 播放页切集机制（PE 影子层）零触碰。
(a) 的 600ms 任期不再需要——流内根本不再出现交接帧，比任期方案更彻底，且没有「任期到期跳变」的二次闪跳。

**验证观察点**：
- 「推荐流末帧交接」日记行应**绝迹**；「推荐流首帧撤盖」耗时应显著回落（盖图只剩本条封面，撤盖仍绑首帧证据口径不变）。
- 用户观感：滑到新条先看到新剧自己的封面（+转圈），不再出现上一部剧的冻结画面。

## 第 5 项 PlaybackEngine 即时上屏复核（PlaybackEngine.swift）

只加触发点，不改自愈逻辑（kernelRehost 与 5 秒看门狗原样）：
- 新增 `softwareImmediatePresentationChecked` 标记（与 softwareNotPresentedLogged 同处声明、同在 startSoftwareKernel 复位，每轮软件装载只评一次）。
- 新增 `scheduleImmediatePresentationCheck()`：软件内核时排 0.8 秒后复核——代次/内核/phase==.ready/非小窗/intentToPlay 守门通过才消耗标记；帧已解出（softwareFirstFrameSeen）但 kernelIsPresented() 为假（脱钩）→ 记「软件内核装载完成即时复核：画面未上屏（视图状态：…），当场重挂不等 5 秒看门狗」+ kernelRehost()。判定条件与 5 秒看门狗的呈现检查同口径；本复核不动看门狗的标记，看门狗仍在 5 秒处兜底复验。
- 触发点两处：`noteSoftwareReady()` 尾（装载完成）、`play()` 软件分支（接管/续播落点）。影子装载 intentToPlay 为假 → 不评、不消耗标记，接管 play() 后才评——正对馈流接管场景。

**验证观察点**：#50 型「软件内核在播但画面未上屏」事件应先出现「装载完成即时复核…当场重挂」行、紧跟「软件视图重挂自愈」，冻结从 5 秒级压到亚秒级；5 秒看门狗的「在播但画面未上屏」行在同类事件中应大幅减少（只剩即时复核也救不回的真脱钩）。

## 未做

- C1 馈流退后台接小窗/保活：按任务书独立一轮，本轮未碰 PlayerView 小窗装配与 PlaybackKeepAlive，updateGate 的挂起合成布尔未拆。

## 自查（swift_pre_push_check 六类 + 损坏扫描）

- 损坏签名：`guard!`、`)??`、`,!` 两文件零命中；`[a-z0-9]!` 仅 PlaybackEngine 3170/3260/3361 三处既有强解包（探针段，未触碰），改动段零新增。两文件花括号/圆括号计数全平衡（SF 412/412、633/633；PE 982/982、1944/1944）。
- 引用核对（规则 6）：盒子/登记表/上下文的每个符号均 grep 到定义——PlaybackEngine 的 shutdown/retireCurrentLoad/load/play/pause/seek/currentTime/softwareControl/player/phase/isCurrentLoadRetired/onProgress 等、StationPlaybackFactory.makeSession/resumeIndex/resumeStart/resolveRequest、FeedResolveCache.take/awaitInFlight/prefetch、HistoryStore.entry(forDramaId:)、SettingsStore 的 speed/autoAdvance/skipOutroSeconds/skipIntroSeconds、TabSelectionStore.home（父级 updateGate 原用）全部对上；FeedCellView 新 init 签名与父级 ForEach 调用逐项一致。
- 六类：① 复杂表达式——新增均为浅层 guard/循环/结构体组装，无深嵌套；② get-only 原地赋值——格子的 drama/chapters/session 转发是只读计算属性，全文无对它们赋值（已 grep 核对）；started/activating/resolving/failed 转发带 setter、赋值合法；③ MainActor——盒子/登记表沿用 FeedDetailCache/FeedResolveCache 的既有口径（普通类、只从 MainActor 上下文调用，内部 Task 继承 MainActor）；PE 新方法用 DispatchQueue.main.asyncAfter + [weak self]，与同文件 scheduleSoftwareLoadFallback 同形；④ ViewBuilder 裸赋值——body 内无赋值，sync 只在事件处理器/任务里调；⑤ struct 内 [weak self]——StationFeed 全部 [weak self] 位于类（FeedResolveCache、FeedShadowBox、PlaybackEngine 均为 class），格子（struct）内无 weak 捕获；⑥ 关联值枚举 == ——FeedActivationOutcome 为无关联值枚举且只用 switch；`phase == .failed` 是既有口径（PlaybackPhase 无关联值比较，先例遍布原文）。
- 首次使用系统 API：无（DispatchQueue.main.asyncAfter、NotificationCenter publisher、Task.sleep 均为仓内既有用法），无需查官方文档。
- 复查中自抓一处并已修：noteShadowCacheMiss 原稿多 bump 一次 shadowGeneration，会让 preheatTask 的 defer 守门误判、preheating 标记残留——已去掉该 bump（miss 时尚无轮询任务在跑，bump 无必要）。
