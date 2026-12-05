# 2.2.13 修复报告（取材日记 #34–#39，绿果 2.2.12 真机证据）

本轮只做缺陷修复与观测补强，未改版本号、未推送。改动文件 5 个：
`Player/PlaybackEngine.swift`、`Player/PlayerView.swift`、`Player/SoftwarePlayerView.swift`、`Views/HomeView.swift`、`Data/DiaryUploader.swift`。`module-config/` 与 LICENSE 未动。75 秒 / 6 次 / 8 秒首帧 / 30 秒等既定数值全部未动（缺陷 1 的等待只花预算内时间，见该条说明，请主聊天裁决）。

---

## 缺陷 1：单变体死节点，恢复链空转快速落页（#38、#39，两次失败页）

**证据**：#38 S2·58 影子预开撞 v6 主机 403，本集计划变体×1；恢复链「无剩余变体可换」，两次重取址均回同一死地址（2–3ms），15:38:09.5 首帧超时进链 → 15:38:22.0 落失败页，进链到落页仅约 12 秒。#39 用户 15:38:52 手动重试仍同地址，链再空转，15:39:34 第二次落页。

**代码根因**（PlaybackEngine.swift）：
- 403 类失败在 `scheduleRecovery`（:5621）走零退避（2.2.5 线 A：明确拒绝时跳过退避立即重取址换路）——前提是「有别的路可换」。单变体计划下轮换必然 exhausted，`reResolveForChain`（:5850）对同一地址按 2.2.11 语义本轮停档返回 nil，随后调用方把手头死计划**立即原样重装**，打开又快速失败（avformat can't open input），一轮约 2 秒；6 次尝试上限在约 12 秒内烧完，`handleFailure` 的尝试耗尽分支落页——75 秒预算根本没用上。
- 2.2.11 日记 #25 已实证：同一 v6 地址被 403 约 105 秒后能变 206 播起来。「无路可走」≠「地址永久死」，缺的是时间，不是路线。

**改法**（PlaybackEngine.swift）：
1. 触发分类抽共用 helper `chainReResolveQualifies(raw:)`（:5818），`reResolveForChain` 改调它，口径与原内联判定逐字一致（403 严格口径 || 回环打开失败）。
2. `scheduleRecovery`（:5743 起「死路等待」块）：轮换 exhausted 且重取址档位没拿到新路线、且失败属上述分类时，重装前先等待一份摊分时长：`min(15, max(3, 剩余预算 / 剩余次数))` 秒（剩余预算 = 75 − chainActiveElapsed；剩余次数 = 6 − recoveryAttempts + 1，含本轮）。等待后按取址回来同一口径复核（代次 / 取消 / loadRetired / phase != .failed / !didShutdown）；等待中预算耗尽的回 `handleFailure` 走其总时限分支正式落页，不在此私自落页。新增计数 `chainSameAddressWaits`（:2014 声明，load() 链重置块随 chainReResolves 一并清零）只驱动节奏与日记序号。
3. 手动重试（#39）：`retryFromUI`（:6087）本身已走 `onRecover("manual_retry", 0)` 新鲜取址、且其后的 `load()` 会整链重置（含 chainReResolves 与链时钟）——代码核对后确认重试入口无「直接撞旧地址」的短路（onRecover 返回 nil 时才回退重开当前请求，属既有兜底）。重试后若仍回同死地址，新链自动受第 2 条死路等待覆盖，不再 40 秒内空转落页。此点未改代码，结论供主聊天复核。

**数值裁决点**：75 秒总时限与 6 次尝试上限**均未突破**——等待只消耗预算内时间，尝试照常计数，落页仍由 handleFailure 的既有判定收口。代价：单变体死节点场景下用户等待从约 12 秒变最长约 75 秒才见失败页（换取节点在预算内自愈的机会，与 #25 实证方向一致）。若主聊天认为等待上限 15 秒偏长，可只调「死路等待」块内的 min/max 常量。

## 缺陷 2：用户在 loading 阶段退出播放页，恢复链不停、后台落失败页（#36）

**证据**：11:30:10.9 进恢复链（单变体空转），11:31:12.5 用户在 loading 阶段退出播放页，链仍在后台继续计时，11:32:53.6 落失败页（75 秒总时限）。

**代码根因**：
- 正常退页路径是好的：PlayerView `.onDisappear`（PlayerView.swift :1338）在非小窗路径调 `engine.shutdown()`，置 `didShutdown` 后 `handleFailure` 入口守卫（PlaybackEngine.swift :5294）会整链拦停。#36 里链却走完了 75 秒并落了 failNow——即该次退页**没有走到 shutdown**（onDisappear 的三分支里走了 PlaybackKeepAlive 托管分支：任一小窗桥 `isActive` 为真即 adopt、不关停；而当时 S2·3 处于 loading、并无真实小窗续播内容），或关停调用未作用于跑链的引擎实例。仅凭已保存的日记摘要无法在两条候选中再细分，故按任务给的备选修法修「链落页这一头」，对两条候选都成立、且不碰《后台播放标准》的正当路径。
- `failNow`（:5980）此前无任何「页面是否还在」的判据：只要链走到终点就置 `.failed` 落页，哪怕页面早已退出、引擎只剩托管/残留。

**改法**：
- PlaybackEngine 新增 `playerPageAttached` 标记（声明在 didShutdown 旁，约 :2263）：默认 true（从未被播放页驱动的引擎——如推荐流格子引擎——行为不变）；`notePlayerPageExited()`（:6064）置假；新增 `notePlayerPageEntered()`（:6082）置真，PlayerView `.onAppear` 在 `start()` 前调用（PlayerView.swift :1335）。
- `failNow` 顶部加前置守卫（:5980）：页面已退出（标记假）且不在软件小窗续播（`!softwarePipActive`）且不在播放中（`!isPlaying`）时，整链作废——取消 recoveryTask / retryTask / 首帧看门狗、复位 recovering、清 intentToPlay、暂停系统内核，记一行「恢复链：播放页已退出且未在续播，整链作废，不落失败页」后返回，不置 `.failed`。
- 不误伤面：退后台不走 onDisappear、标记不变，后台播放/自动小窗/灵动岛链路分毫不动；软件小窗真续播时 `softwarePipActive` 为真、系统内核小窗/后台音频续播时 `isPlaying` 为真，两种正当续播都绕过守卫沿旧路落页收口；页面在场时（含 failInitialLoad 的页级看门狗路径）标记为真，不受影响。

## 缺陷 3：健康播放中误报「加载超时（30 秒没有开始播放）」（#35 两次、#36 一次）

**证据**：#35 10:43:55.3 位置 91/99、缓冲已满时报该超时，1.7 秒后实际 playedToTheEnd；11:22:45.7 再报，同刻心跳显示已上屏。#36 11:24:35.3 正常播放（心跳 101/146）中再报，链以「引擎已关停」收场。

**代码根因**：`scheduleSoftwareLoadFallback`（PlaybackEngine.swift :4152）由**每次** `startSoftwareKernel` 武装一只 30 秒定时器（含同代次重开：换核回退、小窗层恢复重开等），定时器不可取消、只能靠代次/phase 守卫失效。重开把 phase 拉回 `.loading` 后，若 KSPlayer 的就绪状态回调没有再次跃迁（会话已就绪过、状态机不再回 readyToPlay），phase 会一直停在 `.loading`，而帧渲染与进度回调都在正常走——到点时守卫只认 `phase == .loading`，便对着健康播放落锤。`noteSoftwareFirstFrame` 本有「首帧即就绪证据」的对齐逻辑，但它挂在协调器状态回调上，回调不来就没人对齐。

**改法**（:4152 函数内、原代理存活顺延判定之前插入真实状态核对）：
- 已有首帧证据（`softwareFirstFrameSeen || firstFrameEvidenceSeen || kernelHasRenderedFrame()`）→ 记「已有首帧证据，30 秒超时撤销（装载实际已起播）」，调 `noteSoftwareReady()` 按首帧置就绪口径对齐 phase 后返回；
- 或位置已越过起点 1 秒以上且近 35 秒内有进度推进（`lastProgressAt`）→ 同样撤销并对齐，记一行带当前位置；
- 两条都不中才走原有顺延/落锤路径，真·30 秒无首帧无进度的装载行为不变。撤销后若流真卡死，由 ready 后的停滞看门狗（10 秒无进度）接管，分类也更准。30 秒数值未动。

## 缺陷 4：解码停滞被误判网络失败 + 硬解码器会话失效簇（#35、#36）

**证据**：#35 S2·2 位置卡 72/146 约 76 秒、缓冲 146 已满、画面不动，定性「软件内核失败（网络类）：画面长时间没有进度」后 75 秒落失败页——数据面是满的，网络手段（换节点/重取址）注定无效。硬解失败簇两次：FFmpeg(error)「Failed to decode frame (invalid session, -12903)」「hardware accelerator failed to decode picture」×92、「vt decoder cb: output image buffer is null: -17694」×90，出现在恢复链换变体打开时（v13 节点）。

**代码根因**：
- 两处软件内核停滞判定都写死网络口径：进度回调内判定（原 noteSoftwareProgress 尾部）走 `softwareKernelFailed(_:)` 便捷重载、独立看门狗 `armSoftwareStallWatchdog`（:4864）直接传 `forcedKind: .network`。判定只看「位置 10 秒没推进」，不看数据面。
- 解码面信号此前不可查：FFmpeg 日志桥的折叠计数是 `FFmpegDiaryLogHandler` 私有状态、无查询接口（首帧看门狗注释里已注明此限制），引擎定性时拿不到硬解错误量级。

**改法**（小而准，不动卡顿检测体系骨架）：
- SoftwarePlayerView.swift `FFmpegDiaryLogHandler`：新增 `hardwareDecodeErrorCount`（锁保护）与只读查询 `decodeErrorCount`（:1512）；在 `log()` 折叠前对三类签名（`Failed to decode frame` / `hardware accelerator failed` / `output image buffer is null`）计数（被折叠的重复行同样计入）；`beginSession()` 随会话清零。
- PlaybackEngine 新增定性 `softwareStallIsDecodeStall()`（:4799）：缓冲领先 ≥10 秒、或已缓冲至片尾（buffered ≥ duration − 0.5）、或硬解错误计数 ≥20，任一成立即解码停滞，并生成证据文案。
- 新增统一入口 `handleSoftwareStall(generation:)`（:4823），两处停滞落锤点都改走它：定性为解码停滞且本链重建未满 2 次时，记定性行（含证据数值）后**同计划同位置重开软件内核**重建解码会话（走既有 `startSoftwareKernel` 打开口：新 KSPlayer 会话、失效的硬解会话随旧会话拆除；不换节点、不重取址、不记变体排除）；重建达 2 次仍不恢复，记一行后回既有 `softwareKernelFailed(forcedKind: .network)` 进链收口（换变体可能换到可正常解码的编码）。非解码停滞沿旧路分毫不动。新增计数 `decodeRebuildsThisChain`（:2022 附近声明，load() 链重置块清零）。
- 2.2.12 的 `playbackEnded` 守卫在两处调用点原样保留（播完不进本入口）；系统内核停滞判定（tick）不在本缺陷证据内，未动。

## 缺陷 5：首页第一页刷新 CancellationError 被记成失败（累计 4 次）

**证据**：#37 [15:32:36.7]「首页第一页刷新失败：Swift.CancellationError error 1」，与 #28–#30 三次同类。

**代码根因**：HomeView 三处刷新 catch 不区分取消与真失败——`loadFirstPage`（Views/HomeView.swift 约 :600）、`refreshCategories`（约 :532）、启动刷新 catch（约 :507）。SwiftUI `.task` 随页面切换/新刷新被取消时，底层调用以 CancellationError（或归一前的 URLError.cancelled）抛出，一律落「刷新失败」行；`loadFirstPage` 的非保留分支还会顺带清条目/置 errorText。

**改法**：HomeView 新增 `isCancellation(_:)`（:553）：`error is CancellationError || Task.isCancelled || URLError.cancelled` 任一命中即取消口径。三处 catch 命中时只记一行「…刷新被取消（页面切换/新刷新取代），…不记失败」，不清内容、不置 errorText；真失败分支原文案与行为不变。全仓复扫：Views/ 下其余带「失败」的日记行只有 MineView 钥匙串写入真失败（OSStatus），不属此类；FileBrowserView 早已单独 catch CancellationError。刷新逻辑本身未动。

## 缺陷 6a：日记上报「跳过（令牌为空）」（#36 一次）

**证据**：#36 11:33:19.6「后台时间到期，本轮未完成」后 11:33:23.7「跳过（令牌为空）」，但 11:57 启动补发成功——令牌一直在，只是当时读不到。

**代码根因**（Data/DiaryUploader.swift `DiaryUploadKeychain`）：`writeToken`（:63）的 SecItemAdd 属性**未设 `kSecAttrAccessible`**，系统默认 `kSecAttrAccessibleWhenUnlocked`——设备锁屏后 App 在后台被唤醒执行上报时，`SecItemCopyMatching` 被系统挡下（errSecInteractionNotAllowed, -25308），`readToken()` 只返回空串，上层只能记「令牌为空」，真没存（-25300）与读不到无从区分。

**改法**：
- `writeToken` 属性加 `kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock`（仅此一处属性；令牌只有日记仓写权限，此级别与用途匹配）；
- `readToken`（:27）记录最近一次读取状态码到新静态量 `lastReadStatus`；读成功时顺带 `SecItemUpdate` 把存量条目的可访问级别迁移为 AfterFirstUnlock（存量令牌无需用户重粘、下次锁屏后台即可读到；更新失败不影响本次读取）；
- `logSkip`（:425）：blockers 含「令牌为空」时在跳过行尾附「（钥匙串最近读取状态 <码>）」，-25300 与 -25308 从此可分。页面文案（blockers 本身）未动。

## 缺陷 6b：小窗层 failed 恢复无结果行（#34、#35 各一次）

**证据**：「软件内核小窗自有层状态 failed，已 flush 尝试恢复」后无下文，成败未知。

**代码根因**（SoftwarePlayerView.swift `recoverLayerIfFailed`，:1126）：原逻辑只有两条留痕——flush 发起行、状态回到 `.rendering` 时的「已恢复渲染」行。层持续 `.failed`、或离开 failed 停在 `.unknown`、或 tick 停摆时，永远没有结果行。

**改法**（只补观测，不改小窗行为）：新增 `failedFlushStartedAt` / `failedFlushOutcomeLogged` 两枚记账。flush 发起时记时刻并复位结果标记；此后若 10 秒仍 `.failed`，记一行「flush 后 10 秒仍未恢复（状态持续 failed）」；若离开 failed 却没回到渲染，记一行「flush 后未恢复渲染（当前状态：X）」（状态文案 helper `layerStatusText`）。flush 次数、恢复判据（回到渲染才复位 failedFlushActive）与原语义完全不变。局限：层被整体拆除（tick 停摆）时仍无结果行——那已超出「只补观测」的范围，报告备案。

---

## 自查（推送前静态检查六类 + 损坏扫描）

改动文件：PlaybackEngine.swift、PlayerView.swift、SoftwarePlayerView.swift、HomeView.swift、DiaryUploader.swift。

1. **类型检查超时类复杂表达式**：新增表达式均拆为多步 let（等待时长、定性证据、帧证据布尔），无深层嵌套单表达式；字符串拼接沿用文件内既有 `+` 分段写法。
2. **get-only 属性原地赋值**：新增赋值只有局部 var 的属性写（`reopen.startPosition`、`fresh.startPosition` 沿既有同款写法，PlaybackRequest 为 struct 且 startPosition 是 var）、字典下标写（本地 var attributes/baseQuery 副本）、本类私有 var 计数（chainSameAddressWaits / decodeRebuildsThisChain / playerPageAttached / failedFlush* / hardwareDecodeErrorCount / lastReadStatus），无一写 get-only 属性。
3. **MainActor 隔离**：HomeView 改动都在既有 @MainActor 函数内，helper 为同类型 private static；DiaryUploadKeychain 是既有非隔离 enum，新增静态量沿其既有模式（该文件本就无 actor 隔离）；引擎侧改动不跨隔离域新增调用（notePlayerPageEntered 与既有 notePlayerPageExited 同为页面主线程调用的内部方法）。
4. **ViewBuilder 闭包内裸赋值**：PlayerView 只在 `.onAppear` 闭包内加了一句方法调用（与紧邻的 start() 同类），无赋值语句；其余文件无 ViewBuilder 改动。
5. **struct 内闭包 [weak self]/[unowned self]**：本轮未新增任何带 self 捕获的闭包；scheduleSoftwareLoadFallback 的改动在既有类（PlaybackEngine 为 class）的 [weak self] 闭包内续写，合法。
6. **首次使用的系统/C API 签名核对**：本轮首次使用 `SecItemUpdate`——已查官方文档口径：`SecItemUpdate(_ query: CFDictionary, _ attributesToUpdate: CFDictionary) -> OSStatus`，与调用（baseQuery as CFDictionary, 属性字典 as CFDictionary）一致；返回值未使用与本文件既有 `SecItemDelete` 同款（至多警告）。`kSecAttrAccessible` / `kSecAttrAccessibleAfterFirstUnlock` 为 Security 框架文档常量，用法与官方示例一致。`AVQueuedSampleBufferRenderingStatus` 的 `.unknown/.rendering/.failed` 三 case 与文件内既有比较同源，switch 带 `@unknown default`。`CACurrentMediaTime()` 在同类内已有使用，非首次。
7. **附加（技能第七类）**：与带关联值枚举的 `==` 比较——新增比较只有 C 枚举 `AVQueuedSampleBufferRenderingStatus`（无关联值，文件内既有同款比较）与 `URLError.code`（静态成员），无此风险。

**损坏扫描**：五文件 grep `guard!`、`)??`、`[a-z0-9]!`、`,!` ——命中仅为既有合法强解包（`findings.video!.scheme`、`target.url!`、`as!`，均非本轮改动行），无损坏签名；五文件括号/方括号/花括号计数平衡均为 0。

## 未改项及理由

- 缺陷 1 手动重试入口：代码核对后确认已走新鲜取址 + 整链重置，无短路可修（见该条第 3 点），未动 `retryFromUI`。
- 系统内核 30 秒 `scheduleLoadTimeout`（PlaybackEngine.swift :4883）：缺陷 3 的三次证据均为软件内核文案，且该路径已有 `item.status != .readyToPlay` 守卫，未动。
- 系统内核停滞判定（tick 内）：缺陷 4 证据只涉软件内核，未动。
- 小窗层整体拆除时的结果行：超出「只补观测」范围，未动（见缺陷 6b 局限）。
- 75 秒 / 6 次 / 8 秒 / 30 秒全部数值未动；缺陷 1 的等待上限常量（3–15 秒）是本轮唯一新增节奏参数，已在该条标明裁决点。
