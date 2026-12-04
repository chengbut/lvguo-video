# 2.2.10 修复报告

取材：2.2.9 真机日记 issue #21（21:43–21:49）与 issue #19（21:17:55.9）。只改本地，未推送、未改版本号（pbxproj 仍为 2.2.9/44）。改动文件 3 个：`Player/PlaybackEngine.swift`、`Player/PlayerView.swift`、`Player/SoftwarePlayerView.swift`。

---

## 问题一：403 风暴时恢复链在同一死主机上空转

### 定性结论（读代码坐实）

**1. 轮换为何「无剩余变体可换」来得这么快**

轮换（`applyRecoveryVariantRotation`）的候选集只来自手头计划的变体表：`variantAuditTargets` 列出全部可播变体后，候选 = 非所选、带 variant 对象、且 URL 不在链级排除集 `chainExcludedVariantURLs` 里的变体。触发轮换的前提是所选 URL 已被排除、或所选主机已被整台判死（`chainExcludedHosts`：实播 403 严格口径命中即整台入选）。

v26 这集是单主机计划（更早的日记已实证：v26 主机全部变体门控探针 403、实播 Range 也 403——整集 9 个变体全在 v26 上）。首轮失败后 v26 以 403 严格口径整台判死；此后每轮重取址拿回的计划，所选恒为 #1@v26（选流是确定性的），而其余变体要么 URL 已在排除集、要么与所选同为一条地址/无可挑的独立变体——候选集为空，于是每轮都落「无剩余变体可换」。关键缺陷不在轮换本身，而在轮换终局之后：`scheduleRecovery` 对轮换结果不加区分，`rotated=false` 时把同一套计划**原样重装**，整轮盒头审计 + 代理重试 + FFmpeg 打开对着同一堵 403 墙重演，10 秒三轮、黑屏约 24 秒，直到把 75 秒预算/看门狗耗出一个新机会为止。

**2. 原「重取址」为何换不了路**

- 宿主侧其实有真取址：`scheduleRecovery` 每轮经 `onRecover` 回调拿新计划，播放页（PlayerView.recoverRequest 尝试 ≤3）与推荐流的 `session.onRefresh` 都直调 `provider.resolveMedia` 进模块，**不走** FeedResolveCache / episodeCache（那两处只服务馈流激活与切集首开）。`ModuleProvider.resolveMedia` 与 `ModuleRunner.pool.call` 也无宿主侧结果缓存。
- 但有三处让「真取址」换不了路：① 模块回的新计划选流确定性重选 #1，新签名是否换主机全凭模块/CDN 掷骰子，宿主不校验「新计划是否真的新」（所选地址与死地址相同也照装）；② 轮换终局与「取址成功」被同等对待，没有「无变体可换时专门再取一次新计划」的档位；③ PlayerView.recoverRequest 在 attempt>3 后干脆不再问模块，只在旧计划内换变体——单主机计划里换的全是同一堵墙上的其他门。

### 改动（PlaybackEngine.swift）

1. **轮换返回值加 `exhausted` 标记**（:5381 起）：区分「守卫未触发」（exhausted=false）与「真的无剩余变体可换」（exhausted=true，两个落日记的终局出口）。全仓仅 scheduleRecovery 与新档位两个调用点，已同步。
2. **新增重取址档位 `reResolveForChain`**（:5587），`scheduleRecovery` 在轮换后、原样重装前调用（:5535）。位置论证：轮换只能在手头变体表里挑，表里没路时唯一没试过的只剩问模块要全新计划，故排在轮换之后；它失败不新设终局、回落既有阶梯收尾，故排在整链放弃之前。
3. **探针经济**（`probeAllVariants`，:3368）：URL 分组的主机若在本链已被实播 403 判死（`chainHTTP403Hosts`），跳过盒头实探，按 `.unknown("链内同主机已 403，跳过重复探针")` 经同一送达口回结论——403 探针的实际结论本来就只是未判定，门控/审计决策等价，审计行写明跳过原因。只认本链判死集：新链 load 已清集，正常首开探针语义分毫不动；跳过结论不入静态结论缓存（与「未判定不入缓存」既有口径一致）。代理对正常首开的重试语义未动。

### 重取址档位的边界

- **触发**：本轮轮换 exhausted=true，且失败属 403（严格口径 `failureLooksLikeHTTP403Strict`，与主机判死同口径）或回环打开失败（与 handleFailure 豁免判定同口径 `isLoopbackOpenFailure`）。formatFatal 确认重试走 `chainSkipRotationOnce` 跳过轮换，不会进本档位。
- **次数**：每链最多 2 次（新计数 `chainReResolves`，声明 :2013、链重置清零 :2457，与其他链级状态同生命周期）。
- **预算**：每次发起前复核代次、2.2.9 的装载作废标记、以及 `chainActiveElapsed <= 75`（与 handleFailure 总时限同口径、扣后台挂起段）；取址沿用既有 20 秒硬超时（`withTimeout`）。档位回来后 scheduleRecovery 再复核一次代次/作废标记才装载。
- **取址口径**：经既有 `onRecover` 回调，序号传档位自己的次数（1/2）——onRecover 既有阶梯口径里小序号恒走「重新取地址」而非「同计划换变体」，档位要的正是前者（见存疑点 2）。
- **新计划校验**：落日记记旧主机 → 新主机（同主机/已换主机）与所选地址是否为新地址。所选与死地址**完全相同**（模块原样回死地址）→ 本次作废、额度内再取；新计划再走一次轮换，改选成功即返回；轮换仍 exhausted → 继续取下一次。
- **失败收尾**：模块报错/超时（fresh=nil）立即停档；额度用完仍无路 → 返回 nil，调用方以手头计划按既有语义继续（加载/阶梯/终局全走旧路），不新设失败页路径、不无限循环。
- **未动**：75 秒前台预算、变体轮换既有规则、403 零退避直换、解码风暴早退、2.2.9 装载作废语义，全部原样。

---

## 问题二：小窗启动 AVKit -1001（场景未激活）无重试

### 接法

两条小窗路径**不共用入口**：系统内核是 `PiPBridge`（PlayerView.swift），软件内核是 `SoftwarePiPBridge`（SoftwarePlayerView.swift），各自有独立的 start 与失败回调。故两处都接，场景判定收敛为 PiPBridge 上的两个静态函数共用，避免两份口径漂移：

- `PiPBridge.sceneIsForegroundActive()`（PlayerView.swift:88）：任一 connectedScene 处于 `.foregroundActive` 即真（`connectedScenes`/`activationState` 本仓已有先例，非首次使用）。
- `PiPBridge.isSceneActivationStartError(_:)`（PlayerView.swift:99）：NSError domain == "AVKitErrorDomain" 且 code == -1001（与日记原文逐字对齐）。

每座桥各加一套同构的挂起机制（与两桥既有的 pendingStart 模式同构）：

- **启动预检**：PiPBridge 在 `start(manual:)` 调 `startPictureInPicture` 前（PlayerView.swift:152）；SoftwarePiPBridge 在 `startNow(manual:)`——其唯一的系统启动调用点（SoftwarePlayerView.swift:678）。场景未激活 → 不硬调，`deferStartUntilSceneActive` 登记请求并落日记「…小窗启动挂起：场景未激活，待回前台激活后补启」。
- **补启**：一次性观察 `UIScene.didActivateNotification`（queue .main），触发时落日记「…小窗启动补启：场景已回前台激活，补启一次」，置 `sceneRetryInFlight` 后以原 manual 标记重走本桥 start 路径，只补一次。
- **失败捕获兜底**：预检与调用之间的竞态（预检时激活、调用瞬间刚离开）由两桥的 `failedToStartPictureInPictureWithError` 捕获（PlayerView.swift:310、SoftwarePlayerView.swift:859）：命中 -1001 且不在补启中 → 同样挂起等补启，不落终局。
- **降级**：补启再失败（同错二次、其他错误、2.5 秒看门狗无响应、或补启时场景仍未激活）→ 清补启标记，走既有降级：只记日记、手动才 toast，**播放不暂停**（两桥失败路径本就不碰引擎，后台靠音频模式续声，符合《后台播放标准》「再不行降级声音继续播」）。
- **清理**：挂起登记在 didStart / stop / teardown（软件桥为 teardownController）时作废注销观察，防页面退出后迟到补启。软件桥另有一处衔接：控制器重建路径的 6 秒 pending 看门狗在场景补启在途时不抢先弹 toast（SoftwarePlayerView.swift:614）。
- **日记**：挂起与补启各一行（两桥各一份，措辞带内核前缀），失败回调原有的 -1001 原话行保留。

主链路 `canStartPictureInPictureAutomaticallyFromInline`（系统在转场中自启）未动——本次只修手动兜底路在场景未激活瞬间的硬调。

---

## 六类自查结果（swift_pre_push_check）

改动文件：PlaybackEngine.swift、PlayerView.swift、SoftwarePlayerView.swift。

1. **类型检查超时类复杂表达式**：过。新代码均为简单语句；最长表达式是日记字符串拼接，沿用既有 `+` 分段写法；`withTimeout` 调用已加显式类型标注 `let fresh: PlaybackRequest?` 免泛型推断歧义。
2. **get-only 属性原地赋值**：过。新代码赋值对象全是自有 `var`（chainReResolves / chainLastRecoveryRotated / recoveryResolveStartedAt / sceneDeferredStartManual / sceneRetryInFlight / lastStartManual）与结构体副本字段（fresh.startPosition，与既有代码同形）。
3. **MainActor 隔离**：过。新方法与既有同类方法同隔离上下文（引擎方法在既有 Task 闭包内调用；两桥的观察回调指定 queue .main，与 PlaybackEngine 既有 NotificationCenter 观察同形）。
4. **ViewBuilder 闭包内裸赋值**：过。本轮未触碰任何 SwiftUI View 代码。
5. **struct 内闭包 [weak self]**：过。新增 [weak self] 闭包全部位于 class（PlaybackEngine / PiPBridge / SoftwarePiPBridge）方法内。
6. **首次使用系统 API 签名核对**：过。本轮唯一首次使用的系统 API 是 `UIScene.didActivateNotification`，已查 Apple Developer Documentation 的 UIScene 页面核对：`class let didActivateNotification: NSNotification.Name`（"the scene is now onscreen and responding to user events"），与代码中 `forName: UIScene.didActivateNotification` 的用法一致。其余符号（connectedScenes、activationState、NotificationCenter.addObserver(forName:object:queue:using:)、NSError domain/code）本仓均有既有先例，非首次使用；"AVKitErrorDomain" 为 NSError 运行时 domain 字符串，与日记原文逐字一致，非 API 签名。

附加核对：新增/改动引用的每个符号已 grep 回定义（reResolveForChain、chainReResolves、exhausted 三处出口、PiPBridge 两个静态判定、两桥的 defer/clear 与状态变量）；轮换函数签名变更的全部调用点（2 处）已同步；三文件括号/圆括号/方括号平衡差均为 0；损坏签名扫描（guard!、)??、[a-z0-9]!、,!）无新命中——仅有的命中是既有合法强解包（PlaybackEngine.swift:3125 `findings.video!`、:3215/:3316 `target.url!`、SoftwarePlayerView.swift:1398 `as!`），均未触碰。本机无 Xcode 未真编译，CI 仍是第一道真编译。

## 存疑点

1. **「无剩余变体」在 #21 的确切成因无法从宿主侧 100% 锁死**：可以坐实的是单主机计划 + 所选/主机判死后候选集为空的结构（见定性 1）；至于重取址回的新计划里其余变体是「URL 已全被排除」还是「与所选同址/无独立 URL」，取决于模块回包内容，宿主侧不可见。修复对两种情形同等成立：档位以「新计划所选地址是否与死地址相同 + 对新计划再轮换」为准入，不依赖该区分。
2. **档位取址序号与 PlayerView.recoverRequest 阶梯的耦合**：档位传序号 1/2 以确保 onRecover 走「重新取地址」分支，这是依据 recoverRequest 现行实现（attempt ≤3 取址、>3 同计划换变体）的口径；若将来 recoverRequest 的阶梯阈值改动，档位序号需同步复核。推荐流侧 onRecover 不分序号、无此耦合。
3. **-1001 的 domain 字符串口径**：判定用 NSError.domain 字面量 "AVKitErrorDomain"，依据是 #19 日记原文（系统原话行）；AVKit 未向 Swift 暴露该 domain 的常量符号。若后续系统版本改 domain 命名，预检路径仍独立生效（不依赖失败判定），只是失败捕获兜底会失效、退回旧行为，不会更糟。
4. **场景补启的时机语义**：退后台瞬间触发的自动兜底 start 若被挂起，补启发生在用户回到 App 时（场景回 ForegroundActive）——此时小窗会在前台启动，用户随后离开即带窗走；这是《后台播放标准》「重试一次」的字面落点，但与「离开瞬间出窗」的观感差异需真机确认。系统自动链路（canStartAutomatically）不受影响，仍是离开出窗的主路径。
