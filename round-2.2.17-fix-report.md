# 2.2.17 修复报告（只改代码，未推送、未动版本号）

范围：解码停滞恢复链深修（主项）、后台链失败不落前台失败页、单变体 403 死局把预算吃满。
改动集中在一个文件：`ios-native/LvguoNative/Player/PlaybackEngine.swift`。StationFeed.swift / PlayerView.swift / SoftwarePlayerView.swift 未动（第 2 项的引擎侧标记由既有调用形态驱动，盒子侧无需改）。

---

## 第 1 项解码停滞恢复链深修

### 根因（四层，前两层是「静默」的直接成因）

**(a) 首帧看门狗的 8 秒预算是按轮询拍数累加的，不是墙钟。**
`armFirstFrameWatchdog`（PlaybackEngine.swift:5247）旧实现每 0.4 秒一拍 `waited += 0.4`。App 挂起 / 任务冻结期间拍数不走、墙钟照走：挂起一段回来，看门狗账面才等了几秒，要再补满 8 秒前台时间才落锤；而 30 秒加载兜底（`scheduleSoftwareLoadFallback`）是 `DispatchQueue.main.asyncAfter` 墙钟截止，挂起回来立即逾期落锤。#57 实证：重建在 08:55:59.4，兜底在 08:57:44.5 落锤（+105 秒），其间无一条看门狗延长/落锤行——兜底抢在看门狗的解码阶梯（第 2 次重建→换变体）之前收口，且带的是强制网络类定性。

**(b) 重建后的新会话在.loading 阶段没有任何停滞覆盖。**
重建走 `startSoftwareKernel` 同代次重开（handleSoftwareStall，:5095），phase 回到.loading。此后：停滞看门狗 `armSoftwareStallWatchdog`（:5161）的开火条件写死 `phase ==.ready`（:5167），进度回调内的停滞判定依赖 KSPlayer 进度回调——新会话若卡在打开阶段（#57/#58 日记：重建后只有一行「软件内核状态：initialized」，无流信息、无 readyToPlay、无心跳），两路都结构性失效。装载期只剩首帧看门狗与 30 秒兜底两道闸，而 (a) 让前者在挂起后失效，于是唯一出口就是兜底的网络类超时。

**(c) 解码停滞定性不是链级状态，终局必被改判。**
定性只活在重建那一行日记里（旧版无任何链字段）。终局时 `softwareKernelFailed`（:4539）按本次失败的 forcedKind 打「软件内核失败（网络类）」，`failNow`（:6407）的文案只认 reason/probe/formatFatal，原始错误是最后一棒的「加载超时」——#57 的失败页与定性行双双改判成网络类，与链中段的解码定性自相矛盾。

**(d) 看门狗的证据对齐出口静默无痕。**
看门狗每拍以 `kernelHasRenderedFrame()` 对齐证据、命中即 `noteFirstFrameEvidence()` 返回，旧版不落任何日记。事后无从分辨看门狗是被证据撤的、被代次挡的、还是根本没跑——#57 的 105 秒静默排查成本大半在此。

补充说明（不是成因、已排除的嫌疑，免得复查重走）：重建的代理 token 不是被旧会话的延迟注销误杀——`LocalFileServer.registerMediaProxy`（Data/Downloads.swift:1354）每次注册都是新 UUID，`releaseSoftwareProxy` 的 5 秒延迟注销只杀旧 token；重建后看门狗/兜底的代次守卫也都对得上（generation 未变是设计、非泄漏）。重建后 `firstFrameTimeoutsThisChain` 与 `decodeRebuildsThisChain` 本就不清零（只在 load() 链重置处清），证据计数没丢——丢的是看门狗的计时口径与定性落账。

### 改法

1. **看门狗改墙钟计时**（armFirstFrameWatchdog 内）：`waited` 改为 `Date().timeIntervalSince(waitStart)`，延长一轮时重置 `waitStart`；解码风暴采样的 1.6 秒持续判定同步改 Date 基线（`stormSampleStart`）。效果：挂起回来第一拍即按真实已等时长判定（延长判定查代理最近字节时刻，挂起后字节时刻已陈旧、不会误延长），不再补等一轮 8 秒；前台口径与旧版一致（8 秒 + 最多 3 次延长、风暴早退下限 4 秒均不变）。
2. **重建衔接留痕**：新增 `logDecodeRebuildRearmed()`（:5143），两个重建落点（handleSoftwareStall:5119、看门狗落锤处重建分支:5416）在 `startSoftwareKernel` 后各记一行（见下「新增日记行」）。重建本身的武装动作旧版就有（startSoftwareKernel 经 noteKernelOpenStarted 重挂看门狗、重排兜底、重挂停滞看门狗），缺的是留痕与计时口径——本次补齐这两样，不重复造武装。
3. **定性落账为链级状态**：新增 `chainDecodeStallEvidence`（:2092）。两处定性点写入：handleSoftwareStall 判 isDecode 即记（:5103，含重建额度耗尽的收口分支）、看门狗重建分支记（:5402）。清零点与同族计数一致：load() 链重置块（:2622）、recordChainSuccessIfNeeded 播成功处（:4901）。
4. **终局呈现沿用解码类（路由不变、只改呈现）**：
- `softwareKernelFailed`（:4565）：链上有解码定性时，定性行打解码类并附本次原始定性，不再打「网络类」。
- `failNow`（:6503）：在 probe 不支持分支之后、formatFatal 分支之前加解码类文案分支，失败页头行按解码类写（原始错误行照旧附最后一棒的原始错误，定性以头行为准）。
5. **证据对齐出口留痕**（:5296 附近）：看门狗以采样层帧对齐证据收手时记一行再收。

### 新增日记行（原文）

- 重建衔接（两个重建落点共用）：
`解码重建衔接：首帧看门狗已重新武装（8 秒墙钟口径）、加载兜底重新计时，链内计数保留（首帧超时 N 次 · 解码重建 M/2 次）`
- 定性沿用（softwareKernelFailed，链上有解码定性时替代旧定性行）：
`软件内核失败（解码类）：本链已定性解码停滞（<证据>），本次失败不改判（本次原始定性 <kind>：<message>）`
- 证据对齐收手：
`起播首帧看门狗：采样层已有解码帧，按首帧证据到达收手（状态回调未送达）`
- 失败页文案（failNow 解码类分支，「播放失败：」行与页面同文）：
`视频解码停滞（硬件解码会话失效），自动恢复未成功。可重试、换一集或选择其他清晰度。`

### 修复后 #57 型链的预期走向

重建（第 1 次）→ 衔接行 → 新会话挂死在.loading：前台 8 秒（墙钟）看门狗落锤，首帧超时计数 1 → handleFailure 进既有阶梯（换变体/重取址）；再超时且计数 ≥2 + 解码证据 → 重建第 2 次；额度耗尽后终局，定性行与失败页都沿用解码类。挂起场景：回来第一拍看门狗即按真实时长判定，不再被兜底抢先；即便兜底先落锤，定性也不再改判。

---

## 第 2 项 后台链失败不落前台失败页

### 根因（带行号）

真实路径只有一条：馈流盒子的预热装载 `loadShadowFromCaches` 以 `engine.load(…, autoplay: false)`（Views/StationFeed.swift:955）起链 → 引擎恢复链（handleFailure/scheduleRecovery）→ 终局 `failNow`（PlaybackEngine.swift:6407）。

`failNow` 唯一的落页前置守卫是 2.2.13 的页在场守卫，读 `playerPageAttached`——该标记默认 `true`（PlaybackEngine.swift:2405），只有 PlayerView 调 `notePlayerPageExited/Entered` 改它；**馈流盒子引擎从不置假，守卫对馈流引擎恒不触发**。于是后台链与前台链同走落页口径：置.failed、写 failureText、记「播放失败：」行——该行还是 Diary.swift:96 的失败上报触发键，后台链终局连带触发失败自动上报。#52/#56 里两条预热链同秒「双份落失败页」即此路径（前台在播集是另一个盒子的引擎、全程正常）。

与任务提示一致：这不是 2.2.13 守卫失效——那条守卫防的是「播放页已退出」（播放页引擎专用），本项防的是「链根本不是前台链」，两条口径不同、不能合并。

### 改法（引擎侧一处分流 + 一处标记生命周期）

1. 新增链级标记 `chainIsBackground`（:2104），生命周期与 chainStartedAt 对齐：
- 链开始（load() 且非链内重开，即 `!inRecoveryChain` 的重置块，:2626）按发起方式落定：`chainIsBackground =!autoplay`。全仓 load 调用点已核：馈流预热唯一 autoplay:false（StationFeed.swift:955）；馈流整段激活/切集/历史对齐与播放页全部 autoplay:true。**必须按链落定、不能按单次 load 落定**——恢复链重装一律 `load(fresh, autoplay: true)`（scheduleRecovery :6222），按单次参数判会在第一次重装时把后台链翻成前台链。
- 前台接管清除：`play()`（:5491）开头清零——影子接管、续播、手势播放都经 play()，链被呈现给用户的一刻起按前台链对待，之后终局照常落页。
2. `failNow` 顶部加后台分流（:6425，在页在场守卫之前）：`chainIsBackground` 为真时取消恢复/重试/看门狗任务、复位 recovering、停播、phase 置.failed，记一行专用日记后返回——不写 failureText、不记「播放失败：」行（连带不再触发失败自动上报）。
- phase 仍置.failed 是刻意的：盒子的 `watchShadowFirstFrame` 正是以 `engine.phase ==.failed` 为「打开失败」信号走 `releaseShadow`（StationFeed.swift:998、1033），释放后 retireCurrentLoad 作废装载、按既有口径安排一次退避重预开——整条盒子侧收尾链分毫不变。
3. 不误伤面：
- 播放页引擎：装载一律 autoplay:true 起链，标记恒假，分流永不触发；其下一集预开（episode shadow）走协调器影子层、不经 load()/failNow，按现有口径原样。
- 馈流前台链（整段激活 autoplay:true）：标记为假，终局行为与旧版一致（格子自身的 4 次重试 + failed 标记逻辑在盒子/格子侧，未动）。

### 新增日记行（原文）

`后台装载链终局失败：仅记日记并释放自身，不呈现失败页（<reason>：<raw>）`
（已核：不含「播放失败：」「落失败页」两个上报触发子串，不会误触 DiaryUploader 的失败页钩子。）

---

## 第 3 项 单变体 403 死局把预算吃满

### 根因（带行号）

死路等待在 scheduleRecovery 的 `deadEndWait` 分支（PlaybackEngine.swift:6094 起）。旧等待公式（改前:6055-6062）：`min(15, max(3, 剩余预算 / 剩余次数))`，剩余次数 = 6 − recoveryAttempts + 1。两个问题：

1. 单轮封顶 15 秒、且越往后预算被摊得越薄；#54 实证两轮等待 13 秒/15 秒后，尝试次数（6 次，含影子外的主打开/换内核/重取址各轮失败）先于时间耗尽，08:34:32 打开→08:35:29 落页，总共 57 秒，75 秒预算剩约 18 秒没吃到。403 节点的恢复尺度是几十秒级（#25 实证同地址约 105 秒后自愈回 206），等待不够久等于白等。
2. 落页定性丢失：`failNow` 文案只认终局那次失败的 raw——#54 终局 raw 已是 KSPlayer 的笼统错误（code 2），整条链的 403 性质在失败页上看不出来。

### 改法

1. **单变体死路改固定递增阶梯**（:6170 附近）：当前计划 `variants.count <= 1` 时，等待按 `chainSameAddressWaits` 取阶梯 [10, 15, 20, 25] 秒，再以剩余预算封顶（`min(rung, remainingBudget)`)；等待后照旧复核总时限（既有逻辑）、耗尽即落页。阶梯总和 70 秒贴满 75 秒预算，75 秒/6 次总上限均未动。多变体链（variants.count > 1）的死路收尾**保留旧公式分毫不动**（含 15 秒封顶与预算÷次数摊法）。
2. **403 见证落账**：新增 `chainSawHTTP403`（:2110）——`handleFailure` 入口对每次失败的 raw 做既有严格口径判定 `failureLooksLikeHTTP403Strict`（:5920，与主机级 403 排除同一口径），命中即置位；load() 链重置块清零（:2623）。
3. **failNow 文案分支**（:6511，解码类分支之后、formatFatal 之前）：链上见过 403 且非本地文件时，文案写明节点 403 拒绝（见下）。本地文件不走此分支（403 只对远端有意义）。

### 新增/变化的日记与文案（原文）

- 等待行格式不变（既有行）：`恢复链：无新路线可换，同地址等待节点恢复（第 N 次，等待 X 秒，预算剩余约 Y 秒）`——单变体链的 X 将依次呈 10/15/20/25（末轮按剩余预算封顶）。
- 失败页文案（failNow 403 分支）：
`视频打开失败：播放节点拒绝访问（403），已等待节点恢复并多次重试仍未成功。可稍后重试、换一集或选择其他清晰度。`

---

## 静态自查结果（按 swift_pre_push_check 清单逐类）

改动文件只有 PlaybackEngine.swift，逐段读过全部改动区（:2083-2110 状态声明、:2622-2626 load 重置块、:4565-4577 定性行、:4901 成功清零、:5095-5157 停滞处理与衔接行、:5247-5440 看门狗全段、:5491-5497 play()、:5680 附近 403 落账、:6170-6200 等待阶梯、:6407-6530 failNow）。

1. **get-only 属性赋值**：无。本轮新增/修改的赋值目标全是 stored var（chainDecodeStallEvidence / chainIsBackground / chainSawHTTP403 / waitStart / stormSampleStart 等）。StationFeed 的 struct 转发 setter 本轮未触碰（该文件零改动），nonmutating 口径不受影响。
2. **SwiftUI ViewBuilder 闭包内裸赋值**：无。本轮零 View 代码改动。
3. **MainActor 隔离**：无新增风险。改动全在 PlaybackEngine（普通 final class，非 @MainActor）内部，未把任何代码迁出 View、未新增对 SettingsStore/HistoryStore 等 @MainActor 对象的引用；新增方法 `logDecodeRebuildRearmed()` 只读引擎自身状态 + DiaryStore（全仓既有调用口径）。看门狗 Task 闭包的捕获形态未变（仍是既有 `[weak self]` + `guard let self`）。
4. **类型检查超时类复杂表达式**：无新增。等待阶梯用显式 `let` 分步（ladder/rung/waitSeconds 各自成行），无长链嵌套表达式；看门狗风暴条件把可选绑定拆进条件列表（`let sampleStart = stormSampleStart`），与文件既有写法一致。
5. **struct 内闭包 [weak self]/[unowned self]**：无新增。唯一改到的闭包在 class（PlaybackEngine）内，捕获口径未动。
6. **带关联值 enum 的 == 比较**：无新增。failNow 新分支用的是 Bool/Optional 判定（`chainDecodeStallEvidence!= nil`、`chainSawHTTP403`），未对关联值枚举用 ==。
7. **首次使用的系统/C API 签名核对**：本轮未引入任何首次使用的系统 API。只用了 `Date()` / `Date().timeIntervalSince(_:)`——本文件既有大量同签名用例（如 chainActiveElapsed:5760 附近），非首次使用，无需查文档。
8. **附加核对**（AGENTS.md 规则 5/6）：改动后全文括号平衡（{} 1006/1006、() 1994/1994、[] 271/271）；损坏签名扫描（`guard!`、`)??`、`[a-z0-9]! `、`,! `）零命中；每个新引用符号都 grep 到定义并核对：chainDecodeStallEvidence（声明:2092 / 写:5103、:5402 / 读:4565、:6503 / 清:2622、:4901）、chainIsBackground（声明:2104 / 写:2626、:5497 / 读:6425）、chainSawHTTP403（声明:2110 / 写:5680 / 读:6511 / 清:2623）、logDecodeRebuildRearmed（定义:5143 / 调用:5119、:5416）；旧符号 stormSampleWaited 已无残留引用（grep 零命中）。本机无 swiftc/Xcode，未做真编译（与既往口径一致，CI 是第一道真编译）。

---

## 拿不准的点（单列）

1. **#57 静默 105 秒的精确构成无法从日记完全定死。** 可证的是：兜底（墙钟 30 秒截止）在 +105 秒才落锤、且落锤时三路首帧证据全假（它走的是开火分支而非撤销分支），看门狗全程无行。链时钟侧又对不上纯挂起解释：failNow 判「已达总时限 75 秒」要求挂起扣除 <40 秒，但三份日记（#57/#58/#59）里「停滞判定基线：已扣除后台挂起」行出现次数为 0。最可能的复合图景是：一段未被 scenePhase 记账的挂起/冻结吞掉了看门狗的拍数累加（这正是改墙钟要治的），叠加新会话本身卡死在 KSPlayer 打开阶段。本轮改法对两种构成都成立（墙钟判定 + 定性沿用 + 衔接留痕，下次同型事件日记可直接分辨），但「新会话为何卡在 initialized」在 KSPlayer/FFmpeg 打开内部（前有 -12903 硬解会话失效风暴，VT 会话被毒化是首要嫌疑），引擎侧无从根治，只能靠链阶梯绕行——此点请复查时知悉。
2. **墙钟看门狗对系统内核的一个边角行为变化**：装载中退后台超过 8 秒再回前台，若系统内核条目还没 ready，旧版看门狗回前台后重新给满 8 秒，新版第一拍即按墙钟落锤进恢复链（走重取址自救、不是直接落失败页；且链时钟本就扣除挂起段，预算不亏）。判断是可接受且更符合《后台播放标准》的自救口径，但这是本轮唯一波及软件解码链之外的行为变化，请复查确认。
3. **停滞看门狗在同代次内会叠加多只**（既有行为、非本轮引入）：每次 startSoftwareKernel 都新挂一只 `armSoftwareStallWatchdog`，同代次重建/换核后旧环不死、与新环并行自检。靠 lastProgressAt 刷新点防重复开火，功能无害、只是每 5 秒多几次布尔检查。本轮未动它（不在三项范围），仅记录。
4. **顺带发现（未修，不在本轮范围）**：2.2.13 页在场守卫的作废日记行「恢复链：播放页已退出且未在续播，整链作废，不落失败页」含子串「落失败页」，会命中 Diary.swift:96 的失败上报触发键——即链已作废时仍会触发一次失败自动上报。与第 2 项同属「后台事件被当失败页上报」的家族，但属播放页引擎路径、且改动会改变既有上报口径，故本轮只记录不动，请复查决定是否另开小修。
5. **第 3 项阶梯的尝试次数交互**：阶梯把时间预算吃满后，链多半以「总时限耗尽」而非「次数耗尽」收口；若某集失败本身很慢（单轮打开要十几秒），等待轮次会少于 4 轮——这是预算封顶的应有行为，不是缺陷，但真机日记里等待轮次 <4 时不要误判阶梯没生效，看「等待 X 秒」数值是否呈 10/15/20/25 即可。

---

## 改动文件清单

- `ios-native/LvguoNative/Player/PlaybackEngine.swift`（唯一改动文件）：
- 新增链级状态 chainDecodeStallEvidence / chainIsBackground / chainSawHTTP403（:2083-2110）
- load() 链重置块落定/清零三标记（:2622-2626）
- recordChainSuccessIfNeeded 播成功清解码定性（:4901）
- handleSoftwareStall 定性落账 + 重建后衔接行（:5095-5119）
- 新增 logDecodeRebuildRearmed()（:5143-5157）
- armFirstFrameWatchdog 改墙钟计时 + 风暴采样 Date 基线 + 证据对齐出口留痕 + 重建分支定性落账与衔接行（:5247-5440）
- play() 清后台标记（前台接管）（:5491-5497）
- softwareKernelFailed 定性行沿用解码类（:4565-4577）
- handleFailure 入口 403 见证落账（:5680 附近）
- scheduleRecovery 死路等待：单变体固定阶梯（:6170-6200）
- failNow：后台链分流（:6425-6450）、解码类文案分支（:6503）、403 文案分支（:6511）
- `round-2.2.17-fix-report.md`（本报告，新增）

未推送、未改版本号（pbxproj 未动）、未碰 module-config/ 与 LICENSE。
