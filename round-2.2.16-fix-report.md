# 2.2.16 修复报告：播放页退后台再返回——双声道 + 画面不出现

- 时间：2026-12-06
- 依据：`player-bg-return-diagnosis.md`（§1–7；文件内实际含 §0–3 与 §7，修法按主会话任务书的四项执行）
- 基线：2.2.15（提交 7780e92，StationFeed 已是 FeedShadowBox/Registry 结构，诊断旧行号全部按符号名重新定位）
- 范围：只改本地代码，未改版本号、未推送
- 改动文件：`Player/PlaybackEngine.swift`、`Player/SoftwarePlayerView.swift`、`Player/PlayerView.swift`、`Views/StationFeed.swift`

---

## 第 1 项 出声唯一性

### (a) 推荐流侧全屏盖守卫（StationFeed.swift:2306 起，`FeedCellView.activateIfNeeded` 函数头）

守卫加在 `activateIfNeeded()` 本体最前面，一处覆盖全部入口（闸门恢复 `onChange(of: gate.suspended)`、onAppear、`onChange(of: isActive)`、失败手势重试）：

- `showPlayer == true`（本条的全屏播放页还开着）时直接 return，条目引擎不许自行续播/整段激活；
- 守卫命中且引擎竟在出声（`engine.isPlaying`）时先 `engine.pause()` 并记「条目引擎保持暂停（防双声道）」——打开盖子时 `openFullScreen()` 本已暂停，这里是兜底；
- 引擎已暂停但已装载就绪（`started && phase == .ready`，即旧版正会在此续播的状态）时记「条目续播已拦截（防双声道）」留证；其余静默 return，防闸门反复翻动刷日记；
- 播放页关闭的续播走 `onChange(of: showPlayer)` 的 `!shown` 分支，那时 `showPlayer` 已为假，不受守卫影响，原分支保留未动。

### (b) 播放页侧出声仲裁（PlaybackEngine.swift:1913–1963 + init 自登记）

仓内无既有跨引擎可见性（已 grep 确认：无 registry/当前引擎指针），按任务书最小机制新建：

- `private static var audibleRegistry: [WeakEngineBox]`（弱引用盒）：引擎 `init()` 时经 `registerForAudibleArbitration` 自登记（PlaybackEngine.swift:1925、init 内调用）；释放后弱引用自动失效，登记/仲裁时顺手清死条目。deinit 不碰名册，无多线程突变面（引擎的创建与调用都在主线程上下文，与本类既有口径一致）。
- `claimAudibleFocus()`（:1941）：遍历名册，把其他 `isPlaying && intentToPlay` 的引擎逐个 `pause()` 并逐个记日记。只 pause、不 play——任何引擎的续播仍归它自己的页面恢复路径；用户手动暂停的引擎 `intentToPlay == false`，永不被碰。
- 影子不误伤：推荐流影子引擎 `load(autoplay: false)`（intentToPlay 恒假）+ freeze 时已 pause；切集影子是同引擎内的待命层、不是独立引擎。判据天然排除，无需额外标记。
- 不是全局串行锁：只是一次名册遍历（全场引擎个位数），不在任何热路径上加锁/等待。

调用点（全部在 PlayerView.swift，均在「将出声」之前）：

| 调用点 | 行号 | 场景 |
|---|---|---|
| `resumeCheckIfNeeded` | :1860 | 回前台轻量续播（回前台本体/延迟复查/小窗落定三路共用）play 之前 |
| `recoverAfterBackground` 卸空重装分支 | :1934 | 回前台整段重装 `load` 之前 |
| `start()` 延迟首播取址成功 | :1730 | 起播 load 之前 |
| `start()` 直通起播 | :1747 | 起播 load 之前 |

## 第 2 项 小窗挂起补启加代次/场景校验

机制（两桥同构）：登记时记下引擎合成代次快照，触发时校验「代次已推进 ∥ 页内表面已呈上」，任一成立 → 作废补启 + 记日记，不设 `sceneRetryInFlight`、不调 start。

引擎侧（PlaybackEngine.swift）：

- `foregroundRecoveryGeneration`（:2102，private(set)）+ `noteForegroundRecoveryTakeover()`（:2107）：播放页回前台恢复真正接管时推进。接线点：`resumeCheckIfNeeded` 在 play 之前调用（PlayerView.swift:1864）；卸空重装分支不另记——`load()` 本身推进 loadGeneration，代次校验同样过期。
- `deferredStartGenerationToken`（:2114）：`loadGeneration * 100_000 + foregroundRecoveryGeneration`，任一代次推进都变值。

软件桥（SoftwarePlayerView.swift）：

- 新增注入点 `deferredGenerationProvider`（:291）、`deferredPresentedProvider`（:297）与快照 `sceneDeferredGeneration`；
- `deferStartUntilSceneActive`（:556）登记时记快照；didActivate 观察者触发时先过 `deferredStartIsStale`（:600）：代次不等 ∥ `deferredPresentedProvider() == true`（= `engine.softwareControl?.kernelIsPresented()`，渲染视图已入窗在屏）→ 作废并记「软件内核小窗启动补启作废…」；
- `clearSceneDeferredStart` 同步清快照。-1001 失败回路的再登记走同一函数、记新快照，口径一致。

系统桥（PlayerView.swift 的 PiPBridge）：

- 同构：`deferredGenerationProvider`（:42）+ 快照 + `deferredStartIsStale`（:163）；呈上取样不用 provider——桥新增 `weak var hostView`（:49），由 `PlayerLayerView.makeUIView/updateUIView` 注入（:496、:507），触发时 `hostView?.window != nil` 即页内表面已呈上；
- 作废记「系统内核小窗启动补启作废…」。

页面注入（PlayerView.swift `start()` :1646–1658）：两桥共用 `{ [weak engine] in engine?.deferredStartGenerationToken ?? 0 }`；软件桥另注入呈上取样 `{ [weak engine] in engine?.softwareControl?.kernelIsPresented() ?? false }`。

合法补启不受影响的论证：补启的存活前提是页面还在（页面拆除走 teardown → `clearSceneDeferredStart` 已作废登记；小窗已起走 KeepAlive 托管时 didStart 也已清登记）。触发时若页面尚未接管（代次未动）且表面未呈上（视图未入窗），校验放行、原样补启一次——《后台播放标准》0.5 秒出窗（自动链主体，不经本兜底）、重试一次、降级声音继续三项口径均未动。

## 第 3 项 回前台恢复补表面校验 + 未上屏自愈旁路

### 续播前表面校验（PlayerView.swift `resumeCheckIfNeeded` :1834）

续播判定（ready && !isPaused && !isPlaying）通过后、play 之前：软件内核且 `kernelIsPresented()` 为假 → 记「续播前发现软件画面未上屏（视图状态：…），先重挂表面再续播」+ `kernelRehost()`，然后才仲裁（第 1b 项）、记接管代次、play。三路调用方（回前台本体/延迟复查/小窗落定）全部经此一处，覆盖一致。

系统内核侧：**无等价机制，本轮未动（按任务书口径）**——系统表面是 AVPlayerLayer，由 AVKit 与系统小窗恢复链管理；引擎侧只有 presentationSize 的 KVO，没有 `kernelIsPresented` 式取样、也没有重挂动作可调。本轮不自创。

### 未上屏自愈旁路（PlaybackEngine.swift）

- 协议 `SoftwareKernelControlling` 新增 `kernelPiPActuallyActive() -> Bool`（:1882）；唯一实现者 Coordinator（SoftwarePlayerView.swift:2664）：`pipBridge?.isActive == true || pipBridge?.controllerIsActive == true`；桥新增地面真值取样 `controllerIsActive`（SoftwarePlayerView.swift:627）= `controller?.isPictureInPictureActive ?? false`。
- 引擎新增 `softwarePipActuallyBlocking`（:2281）：`softwarePipActive` 为真 **且** 桥真实会话在跑才为真；旗真而会话不在跑（旗卡死）、或控制面已注销，都不阻塞。
- 四处守卫由 `!softwarePipActive` 改为 `!softwarePipActuallyBlocking`：
  1. 装载完成即时上屏复核（:4662，2.2.15 第 5 项，与未上屏自愈同族）；
  2. 未上屏重挂自愈（:4782，noteSoftwareProgress 内、ready 满 5 秒判定）；
  3. 进度回调内停滞判定（:4817）；
  4. 独立卡顿看门狗 armSoftwareStallWatchdog（:5094）。
  诊断 §3.2(b) 指「卡顿看门狗同被此旗关死」，故 3、4 与自愈一并放行；真小窗在跑时桥状态为真、阻塞判定与旧版完全一致，不误伤小窗期判定暂停。
- **刻意未动**：failNow 的落页前置守卫（:6281）仍吃 `!softwarePipActive`——那是「页面已退且未在续播才作废整链」的判定，与自愈无关，语义不同，不在本项范围。

## 第 4 项 看门狗基线排除后台时长

落点：`noteAppForegrounded()`（PlaybackEngine.swift:5721）一处，三路消费者共用同一基线 `lastProgressAt`，改一处全覆盖：

- 结算挂起段时把 `lastProgressAt` 整体后移 `suspended` 秒（停滞计时只算前台活跃时长，与恢复链时钟 `chainActiveElapsed` 同口径）；挂起 ≥10 秒时记「停滞判定基线：已扣除后台挂起 N 秒（回前台不按后台时长误判卡顿）」。
- 覆盖的判定：软件内核进度回调内停滞判定（:4817）、独立看门狗 armSoftwareStallWatchdog（:5094）、系统内核 tick 的 position_stalled 判定（三处同吃 lastProgressAt）；30 秒加载兜底的「近期有进度」实证检查（原 :4242 一带）同吃此基线，后移后按活跃时长口径判读，与其本意一致。
- 不给真卡顿豁免：后台期间位置真有推进时，进度回调本就刷新 lastProgressAt 且先行结算挂起段（chainSuspendedSince 被健康进度复位），noteAppForegrounded 直接早退、无后移——后移量严格等于「位置没动且挂起未结算」的时长。
- 上限未动：75 秒/6 次恢复链预算、解码重建每链 ≤2 次均未触碰（本项只动基线记账）。

---

## 新日记行清单

| 日记行 | 出处 | 含义 |
|---|---|---|
| `出声仲裁：《A》将出声，已暂停另一正在出声的引擎《B》（同一时刻只许一个引擎出声）` | PlaybackEngine.claimAudibleFocus | 仲裁真开火（每暂停一个引擎一行） |
| `推荐流：《…》全屏播放页开着，条目引擎保持暂停（防双声道）` | StationFeed 守卫 | 盖开着时条目引擎竟在出声、被按回暂停 |
| `推荐流：《…》全屏播放页开着，条目续播已拦截（防双声道）` | StationFeed 守卫 | 盖开着时条目续播被拦截（引擎已装载就绪、本会续播） |
| `软件内核小窗启动补启作废：页面已回前台且引擎已被页内恢复接管，不与页内恢复并发` | SoftwarePiPBridge | 软件桥迟到补启被作废 |
| `系统内核小窗启动补启作废：页面已回前台且引擎已被页内恢复接管，不与页内恢复并发` | PiPBridge | 系统桥迟到补启被作废 |
| `…：续播前发现软件画面未上屏（视图状态：…），先重挂表面再续播` | PlayerView.resumeCheckIfNeeded（前缀为来路 source） | 续播前表面校验开火、先重挂 |
| `停滞判定基线：已扣除后台挂起 N 秒（回前台不按后台时长误判卡顿）` | PlaybackEngine.noteAppForegrounded（N≥10 才记） | 基线扣除留痕 |

## 验收观察点（真机/日记 #51 起）

1. 复现原场景（推荐流点进播放页 → 退后台 → 返回）：**不应再出现两道声音**。日记里若见「条目续播已拦截」或「出声仲裁」行，即守卫/仲裁在实证路径上开过火；两者都不见且无双声，说明闸门续播在守卫处静默拦截（引擎未就绪形态）。
2. 回前台后画面应直接在页内出现；若表面曾脱钩，应见「续播前发现软件画面未上屏…先重挂表面再续播」紧跟续播行，而不是等 5 秒看门狗的「软件内核在播但画面未上屏」。
3. 退后台小窗没起来的场次，回前台时应见「…小窗启动补启作废」而非「…小窗启动补启：场景已回前台激活，补启一次」+「…小窗已开始」；页面不应再被黑底占位层盖住。
4. 后台停留 >10 秒回前台：应见「停滞判定基线：已扣除后台挂起 N 秒」，且其后**不应**紧跟无谓的「卡顿定性：解码停滞…重建解码会话」或系统侧 position_stalled 失败（真卡顿除外）。
5. 《后台播放标准》回归项：退后台 0.5 秒内出小窗（自动链）、小窗中回前台不被恢复链打架（recoverAfterBackground 的小窗跳过分支未动）、手动暂停回前台保持暂停（resumeCheckIfNeeded 的 !isPaused 判据未动；仲裁从不 play 任何引擎）、灵动岛让位（onSoftwarePiPActivity 链未动）。
6. 影子回归项：推荐流滑到下一条仍应见「影子接管」且无「出声仲裁」误伤影子的行（影子 intentToPlay 恒假）；播放页切集影子同理。

## 待主会话裁决 / 已知残余（不在本轮四项内，未自创机制）

1. **补启校验的时序残窗**：didActivate 观察者与 SwiftUI scenePhase onChange 的先后无官方保证。若观察者先跑、且那一刻页内视图尚未重新入窗（presented 取样为假）、恢复代次也未推进，补启仍会放行——随后页面恢复见小窗已起会跳过（小窗落定后有补续播 + 本轮第 3 项重挂兜底）。窗口很窄，但不是零；要彻底关死需要页面侧对「前台时小窗被拉起」的反制（如前台 didStart 即停窗），属新机制，待裁决。
2. **KeepAlive 小窗引擎 × 推荐流格子接管双声——已实施（主会话裁决后补修，2026-12-06）**：裁决结论：仲裁双向化——用户点播/滑到新内容即让小窗内容让位暂停，与播放页侧同口径。格子侧落点共三处，全在 `Views/StationFeed.swift`：
   - `StationFeed.swift:2416`（格子 `activateIfNeeded` 续播/影子接管支，`engine.play()` 之前）：**主落点**。任务书点名的缺口路径（播放页小窗中退出 → 全屏盖关闭 `!shown` 分支 → 本支续播）唯一经过这里；同支的影子接管（摘影子身份、解静音后 play）也在这里出声，一并覆盖。`syncFromHistory` 若切了集、其异步装载（`autoplay: true`）落地出声在本行之后，同一 claim 已先行暂停对方，不另设点。
   - `StationFeed.swift:807`（盒子 `attemptActivation` 缓存命中支，`engine.load(..., autoplay:)` 之前）与 `:836`（同函数取址解析支，`engine.load` 之前）：整段首开激活的出声点。两处均以 `if autoplay` 守门、且位于闸门挂起检查之后（挂起暂不装载的 deferred 出口在其前，不会白 claim）；与播放页侧 `start()` 两处 load 前 claim（:1730/:1747）同构。
   - **选点理由**：候选两处（盒子 attemptActivation 成功尾 vs 格子 activateIfNeeded 成功尾）各只覆盖一条出声路径——点名缺口走格子续播支的 `play()`、根本不经 attemptActivation；滑到全新条目首开则走 attemptActivation 的 `load(autoplay: true)`、不经续播支。故按「引擎实际开始出声点」逐点落：续播支一处 + attemptActivation 两装载支各一处，没有一处能单独覆盖全部。
   - **未设点的出声调用（已核对，属可证无操作）**：盒子 `advanceEpisode`（`engine.load(autoplay: true, isSwitch: true)`）只由本引擎自身的 onEnded/onOutroReached 回调触发——回调响时本引擎就是正在出声的那个，按仲裁不变量此刻无其他引擎在出声（任何其他出声者都会先 claim 把本引擎暂停，暂停的引擎走不到集尾），claim 在此恒为空转，不设。
   - **影子未触碰**：预热走 `loadShadowFromCaches`（`autoplay: false` + 开流前静音），全文三处 claim 均不在该路径上；冻结/待命不调 claim。被暂停方若是 KeepAlive 托管的小窗引擎属预期让位（用户点小窗回播放页时，播放页恢复路径会再 claim 回来）；日记行复用既有「出声仲裁：《A》将出声，已暂停另一正在出声的引擎《B》…」，未新造。
   - **自查**：符号核对——`claimAudibleFocus()` 定义在 PlaybackEngine.swift:1941（实例方法、无参、跳过自身、判据 `isPlaying && intentToPlay`），三处调用与定义对齐；损坏签名 `guard!`、`)??`、`,!`、`[a-z0-9]!` 在 StationFeed.swift 全文零命中；花括号/圆括号/方括号计数全平衡（417/417、642/642、122/122）。六类逐项过：① 新增均为单行方法调用与一层 `if autoplay`，无复杂表达式；② 无任何赋值新增；③ 三处均在既有 async 方法内、与同函数既有 `engine.load/play` 调用同隔离口径，无新增跨越；④ 改动不在 ViewBuilder/body 内；⑤ 未新增任何闭包（无 [weak self] 问题）；⑥ 未新增枚举比较。首次使用系统 API：无（claimAudibleFocus 是仓内方法，非系统 API）。版本号未动、未推送。75 秒/6 次上限未触碰，无节流。
3. **第 4 项子形态**：后台期间「先推进、后停滞」（如音频先播后被系统停）时，健康进度已先行结算挂起段，基线不后移——回前台若位置仍不动，停滞判定按既有口径开火。此形态下停滞有一部分确实发生在「应用无能为力」的时段，但链时钟同口径（挂起段已被健康进度结算），本轮保持两条时钟口径一致，未单独处理。
4. 闪退（诊断 §7）：本轮未专门追；四项改动均未新增时序竞争（补启作废反而减少一路并发）。崩溃定性仍等日记 #51 尾段形态。

## 自查（swift_pre_push_check 六类 + 损坏扫描 + 规则 6）

- **符号核对（规则 6）**：本轮全部新符号已逐个 grep 到定义——`claimAudibleFocus`/`registerForAudibleArbitration`/`foregroundRecoveryGeneration`/`noteForegroundRecoveryTakeover`/`deferredStartGenerationToken`/`softwarePipActuallyBlocking`（PlaybackEngine）、`kernelPiPActuallyActive`（协议 :1882 + Coordinator 实现 SoftwarePlayerView:2664，**全仓唯一实现者**）、`controllerIsActive`（SoftwarePlayerView:627）、两桥的 `deferredGenerationProvider`/`deferredPresentedProvider`/`deferredStartIsStale`、PiPBridge `hostView`（定义 :49、注入 :496/:507）；全部调用点与定义对齐。既有符号 `kernelIsPresented`/`kernelViewStateDescription`/`kernelRehost`（协议既有成员）、`engine.activeKernel`/`engine.phase`（PlayerView/StationFeed 既有用法）均已核对存在。
- **损坏签名**：`guard!`、`)??`、`,!` 四文件零命中；`[a-z0-9]!` 命中 3 处均为未触碰的既有探针段强解包（PlaybackEngine:3264/3354/3455 `url!`/`video!`），改动段零新增。四文件花括号/圆括号/方括号计数全平衡（差均为 0）。
- **六类**：① 复杂表达式——新增均为浅层 guard/三元/一次乘加（代次合成），无深嵌套长链；② get-only 原地赋值——无（新赋值全是 stored var：两桥的 sceneDeferredGeneration、hostView、provider 闭包属性）；③ MainActor——新增代码沿本类既有口径（引擎/桥均为普通类、只从主线程上下文调用；观察者显式挂 .main 队列）；④ ViewBuilder 裸赋值——无（PlayerView 改动在 start/resumeCheckIfNeeded/recoverAfterBackground 普通方法与 UIViewRepresentable 的 make/update 内，非 body）；⑤ struct 内 [weak self]——无（新闭包在两个 class 桥内用 [weak self] 合法；PlayerPage 是 struct，其 start() 内新闭包沿既有口径用 [weak engine] 抓值、未用 [weak self]；StationFeed 改动在 async 方法内、无新闭包）；⑥ 关联值枚举 == ——无新增（`phase == .ready` 是既有无关联值枚举的既有口径）。
- **首次使用系统 API**：本轮唯一首次使用的是 `AVPictureInPictureController.isPictureInPictureActive`。Apple 官方文档页正文抓取失败（JS 页无可抽文本），改以 Apple 官方文档《Adopting Picture in Picture in a custom player》示例代码核对：`if pipController.isPictureInPictureActive { … }`——实例只读 Bool 属性，与本轮 `controller?.isPictureInPictureActive ?? false` 用法一致。其余（UIView.window、UIScene.didActivateNotification、NotificationCenter）均为仓内既有用法。
- 版本号未动、未推送。
