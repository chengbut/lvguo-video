# 2.2.9 修复报告：僵尸看门狗（装载释放后看门狗/恢复链自持循环）

状态：本地改完，未推送，未改版本号。改动文件 2 个：`Player/PlaybackEngine.swift`、`Views/StationFeed.swift`。

## 证据回顾（2.2.8 真机日记 issue #8，A 段 20:55）

推荐流预热条目《主妇的底牌》的一次装载在 20:55:03.7 被影子释放后，其首帧看门狗在 10.9 / 19.9 / 29.6 三次开火（每次恰为上一轮恢复链重装后 8 秒），每轮恢复链「无剩余变体可换」后重装同一计划、再武装新看门狗，形成 8 秒一轮的自持循环，每轮真发网络请求（探针/计划审计行齐全）；第三轮发生在用户退出播放页之后。第二轮与用户切集影子接管（21.9，接管成功 22ms）同秒交错，运气好没打架。

## 根因（指到具体函数/行）

1. **释放路径不碰引擎装载生命期**：`StationFeed.releaseShadow(reason:)`（StationFeed.swift，原 2008）是全部影子/预热释放路径的唯一汇点（滑过 / 条目离场 / 打开失败 / 内存警告四入口），它对引擎只做 `engine.pause()` + 摘影子身份 + `started = false`。引擎侧这次装载仍是当前代次（`loadGeneration` 不变）、`phase` 停在 `.loading`。
2. **看门狗的全部守卫都拦不住**：`armFirstFrameWatchdog`（PlaybackEngine.swift）的 tick 守卫只有代次相等、`firstFrameEvidenceSeen` 为假、phase 为 `.loading`（或软件内核 `.ready`）——对已释放装载三条全满足，于是满 8 秒照常 `handleFailure`。全仓看门狗取消点只有五处：`load()`、`shutdown()`、`failNow()`、`noteFirstFrameEvidence()`、`arm` 自身重挂；释放路径一处都不沾。
3. **恢复链把循环闭环**：`handleFailure` 的代次门只拦过期代次，本次装载在那个引擎上仍是当前代次、拦不住；链走到 `applyRecoveryVariantRotation` 无剩余变体时原样返回计划，`scheduleRecovery` 随即 `load(fresh)` ——新装载经 `noteKernelOpenStarted` 再武装一只新看门狗，8 秒后重复。
4. **13.8 的「关停」为何没救**：事件 2 里重装的引擎 13.8 有关停行、看门狗 19.9 仍开火——表面层拆除 / `kernelStop` 只停 KSPlayer 层，不触及引擎的 `firstFrameWatchdogTask`（取消点清单如上，无一在表面拆除路径上），与代码事实一致。
5. **首帧证据为何不置位**（任务点 4 核对结论：证据路径确有缺口，已修）：软件内核的证据置位唯一通道是 KSPlayer 状态委托回调（`SoftwarePlayerView.swift:2045` 的 `player(layer:state:)`，其 2146 行在回调内查 `kernelHasRenderedFrame()` 后转发 `engine.noteSoftwareFirstFrame()`），外加影子接管点（1929）。已暂停/脱离窗口的装载即使帧真渲染（12.2 采样层速率行证明帧在流——采样旁路直读层、不经状态回调），若此后不再发生状态跃迁，回调不再进来，证据永不置位，看门狗只能满 8 秒误开火。引擎侧本就有同一口径的现成信号（`softwareControl?.kernelHasRenderedFrame()`，查 MetalPlayView 的 pixelBuffer 有无，StationFeed 的影子证据 `shadowFirstFrameEvidence()` 用的正是它），看门狗此前没用。

## 修法（选型说明）

采用「显式作废 + 三道标记校验」而非单纯给释放路径加一个 cancel 调用：释放路径未来还会新增，只取消任务挡不住已在途的恢复链取址与迟到的内核失败回调；代次自增方案牵动面大（`loadGeneration` 被会话/激活多处引用）。新增引擎级标记 `loadRetired`：

- 置位/取消集中在引擎一处（`retireCurrentLoad`），释放路径只调一次；
- 看门狗 tick、`handleFailure` 入口、`scheduleRecovery` 重装前三处认标记断链，任一漏网其余兜底；
- `load()` 复位标记，新装载语义与旧版逐字一致（当前代次真卡死 8 秒仍进恢复链；75 秒预算、变体轮换、代理存活延期、解码风暴早退 waited≥4s 下限全部未动）。

## 每处改动

### PlaybackEngine.swift

1. **2062（新增字段）**：`private var loadRetired = false`，附根因注释，挨着 `firstFrameWatchdogExtensions` 声明。
2. **2284–2311（新增方法）**：`func retireCurrentLoad(reason: String)`——已释放重复调用直接返回；置 `loadRetired`、当场取消 `firstFrameWatchdogTask` / `recoveryTask` / `retryTask`、复位 `recovering`，落日记「装载已随释放作废（…）：看门狗与恢复链终止」。
3. **2427（load 内）**：状态复位区新增 `loadRetired = false`（挨着 `firstFrameEvidenceSeen = false`）。
4. **4769–4772（arm 函数头注）**：补装载生命期绑定说明。
5. **4785–4820（看门狗 tick）**：循环守卫重排——先 `guard let self`，再查 `loadRetired`（命中落日记「首帧看门狗随装载释放作废」收手；放在 `Task.isCancelled` 之前，保证释放后任务再醒一拍时验证行必落），然后原代次/证据守卫、原 phase 守卫不变；phase 守卫后、`waited += 0.4` 前新增软件内核证据对齐：`softwareControl?.kernelHasRenderedFrame() == true` 时按证据到达处理（`noteFirstFrameEvidence()` 置位+撤狗）后返回。误置风险已核：每次软件打开都新建 `KSPlayerLayer`（SoftwarePlayerView.swift:1745）与新渲染视图，pixelBuffer 初始为空，读到的只可能是本次装载自己的帧。
6. **5094–5106（handleFailure 入口）**：代次门之后、一切记账之前新增 `loadRetired` 校验，命中落日记「恢复链：装载已随释放作废，失败不再处理」整链终止。
7. **5462–5474（scheduleRecovery 任务内）**：取址回来、代次校验与 `recovering = false` 之后、真正 `load(fresh)` 之前新增 `loadRetired` 校验，命中落日记「恢复链：装载已随释放作废，放弃重装」终止（覆盖 retire 时任务已在 await 取址、取消拦不住的情形；fresh 为空的再入 handleFailure 分支由第 6 处兜底）。

### StationFeed.swift

8. **2016–2023（releaseShadow 内）**：`engine.pause()` 后新增 `engine.retireCurrentLoad(reason: "推荐流影子释放：\(reason)")` + 根因注释。四条释放入口（onChange isNext 的「已被滑过」、onDisappear 的「条目离场」、startPreheat/watchShadowFirstFrame 的「打开失败」、内存警告）全部经 releaseShadow 汇点，一处接线全覆盖。

## 对照表：装载终止方式 → 看门狗如何作废

| # | 终止方式 | 看门狗作废方式 | 出处 |
|---|---|---|---|
| 1 | 新装载取代（load()） | load() 开头当场 cancel 旧狗；新打开重新 arm（既有） | PlaybackEngine 2386 |
| 2 | 引擎关停 shutdown() | 当场 cancel（既有） | PlaybackEngine 2265 |
| 3 | 落失败页 failNow() | 当场 cancel（既有） | PlaybackEngine 5551 |
| 4 | 首帧证据到达 | noteFirstFrameEvidence 当场 cancel（既有）；2.2.9 起看门狗每拍以 kernelHasRenderedFrame 自查补置位 | PlaybackEngine 4916 / 4805–4820 |
| 5 | **推荐流影子释放**（滑过/离场/打开失败/内存警告） | **2.2.9 新增**：releaseShadow → retireCurrentLoad 当场 cancel + 置 loadRetired；tick 自检、handleFailure 入口、scheduleRecovery 重装前三道标记校验断链 | StationFeed 2023；PlaybackEngine 2296/4791/5100/5468 |
| 6 | 推荐流预热取消（在途、装载未发） | 预热任务取消即无装载无狗；装载已发出的情形必伴 shadowEngaged，同拍 releaseShadow 走第 5 行 | StationFeed 1317–1331 |
| 7 | 推荐流旧条滑走（onChange isActive=false） | **有意不作废**：引擎与装载保留待滑回续放，续放分支（activateIfNeeded）只 play() 不重新 arm——作废会让真卡死的装载滑回后无人看守；该装载仍是引擎活跃装载，看门狗继续守是正确语义。三连事件均为影子装载，不在此列 | StationFeed 1340–1370 |
| 8 | 条目视图 onDisappear | pause + 2 秒延迟 shutdown → 走第 2 行；2 秒窗口内装载仍属活跃（视图可重现、延迟关停可撤销），狗开火属正常失败语义 | StationFeed 1397–1420 |
| 9 | 软件表面拆除 / kernelStop（13.8 型「关停」） | 只停层不及引擎，狗存活——旧版事件 2 的漏点；2.2.9 后若该装载已经第 5 行释放，标记兜底断链；未释放则仍是活跃装载，继续守 | 根因 §4 |
| 10 | 播放页切集影子（引擎内待命层）释放 | 与主装载无关：影子失败走 noteShadow* 通道、不经 handleFailure，主装载的狗不受影响（既有） | PlaybackEngine releaseEpisodeShadow |

## 热路径核对

看门狗 0.4s tick 新增成本：一次布尔读（loadRetired）+ 软件内核装载期一次可选链调用（kernelHasRenderedFrame，仅读 pixelBuffer 有无，O(1)）；字符串只在作废/证据命中（终局）时构造。handleFailure / scheduleRecovery 的校验均为入口一次布尔读。无锁外 IO、无每拍分配。

## swift_pre_push_check 六类自查（改动文件：PlaybackEngine.swift、StationFeed.swift）

1. **类型检查超时类复杂表达式**：新增代码均为简单语句；最长表达式为 tick 内双条件 `if`（内核相等 + 可选链布尔比较），无嵌套长链。通过。
2. **get-only 属性原地赋值**：新增赋值只有引擎类内部自有存储属性（loadRetired / recovering / 三个 Task 句柄），均为 `var`；StationFeed 只调方法不赋值。通过。
3. **MainActor 隔离**：`retireCurrentLoad` 与既有 `engine.pause()` / `engine.play()` 同为引擎普通方法、同一调用语境（releaseShadow 紧邻上一行就是 engine.pause()），隔离口径与现存调用点完全一致，无新增跨隔离调用。通过。
4. **ViewBuilder 闭包内裸赋值**：StationFeed 改动在普通函数 releaseShadow 内，不在任何 ViewBuilder 闭包里；PlaybackEngine 非视图文件。通过。
5. **struct 内闭包 [weak self]**：本次未新增任何闭包；看门狗 Task 闭包为既有代码且宿主是 class。通过（StationFeed:473 的 [weak self] 为既有代码、未触碰）。
6. **首次使用系统/C API 签名**：本次未引入任何新的系统/C API；用到的 `kernelHasRenderedFrame()`、`noteFirstFrameEvidence()`、`DiaryStore.shared.add` 均为工程内既有符号，已逐个 grep 回定义核对签名（kernelHasRenderedFrame 为 SoftwareKernelControlling 协议既有要求，PlaybackEngine:1876；noteFirstFrameEvidence 为同类私有方法，4910 附近）。无需查 Apple 文档。通过。

符号回查（AGENTS.md 规则 6）：`loadRetired` 定义 2062，引用 2297/2427/4791/5100/5468；`retireCurrentLoad` 定义 2296，唯一调用 StationFeed:2023；`kernelHasRenderedFrame` 协议声明 PlaybackEngine:1876、实现 SoftwarePlayerView:2451。括号平衡两文件均为 0 差。

损坏签名扫描：`guard!`、`)??`、`,!` 无命中；`[a-z0-9]!` 命中 3 处均为既有合法强解包（PlaybackEngine:3118 `findings.video!.scheme`、3208/3309 `target.url!.absoluteString`），非本次改动、未动。

## 仍存疑点

1. **retryTask 的在途窗口**：`retryFromUI` 的取址任务只校验代次；retire 会 cancel 它，但已在 await 中的任务取消不保证拦截，回来仍可能 load()。实际不可达：retryFromUI 只由播放页 UI 触发，播放页引擎从不走 releaseShadow 释放；且 load() 本身会复位 loadRetired，语义自洽。未加校验，留记备查。
2. **证据对齐的边界**：看门狗以 kernelHasRenderedFrame 补置位只设证据标记并撤狗，不做 noteSoftwareFirstFrame 的置就绪（phase 推进仍归状态回调）。若某装载帧已渲染但状态回调永久丢失，phase 停在 .loading 的最终兜底仍是既有 30 秒加载超时——那是另一个既有议题，本轮不动。
3. **事件 2 的 13.8 关停行原文**未逐字回读（依据是取消点清单与表面拆除不触及引擎任务的代码事实）；2.2.9 上线后若日记出现「首帧看门狗随装载释放作废」或「装载已随释放作废」行，即为本修复的现场验证点。
4. 本机无 Xcode，未真编译；语法层已做括号平衡与逐段回读，CI 为第一道真编译（按既有惯例）。
