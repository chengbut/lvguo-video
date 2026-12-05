# 2.2.14 修复报告（推荐流起播三修 + 播放器两小修）

- 时间：2026-12-06
- 范围：只改 `Player/PlaybackEngine.swift`、`Views/StationFeed.swift` 两个文件。未改版本号、未推送。
- 依据：`feed-start-stutter-diagnosis.md`（根因 1/2/3）+ 日记 #42（小修 A）、#43（小修 B）。
- 硬约束遵守：75 秒/6 次恢复链上限未动；无任何节流/降级换等待机制；两个影子都是开到首帧即冻结（freezeShadow 原样），不在后台继续解码。

---

## 根因 1：门控 hasKey 不等探针（PlaybackEngine.swift，runVariantGate，3460 起；新增块在函数尾 ≈3610–3630）

**改前**：load 必须等所选变体的盒头探针结论到达才能决策打开（onTargetVerdict 收到所选结论、或 completion/timeout 走 evaluate）。hasKey 时 evaluate 的每条分支都收敛到 decide(nil, false)（明文/未判定直接打开；加密 + hasKey 按原计划打开），等待纯属白等——实测门控长尾 2–3 秒全在此。

**改后**：probeAllVariants 照常并发发出后，若 `selected.hasKey` 立即落一行日记并 `decide(nil, false)` 按原计划打开；探针继续在后台跑完。

**门控分支逐个核对（结论消费点全查）**：
- 探针审计日记：写在 probeAllVariants 的 deliver 送达口内，只受 `generation == loadGeneration` 把关，不受 decided 影响 → 后台审计行照常落。
- 结论缓存回写：deliver 内 storeVariantVerdict 独立完成 → 后续命中缓存不受影响。
- 403 定性：不经门控结论——走实播失败在 handleFailure 的记账（failureLooksLikeHTTP403Strict → chainHTTP403Hosts），本次未触碰。
- 加密判定/改选：evaluate 的明文改选、带钥改选只服务「所选已判定加密且无密钥」；hasKey 时 evaluate 本就先于这些分支 decide。跳过等待后不可达的分支与改前完全一致。
- 「全部加密不可解」：evaluate 里排在 hasKey 分支之后，hasKey 时永不成立 → failNow(allEncrypted) 语义不变。
- 4 秒超时与 completion 的 evaluate 调用：decide/evaluate 均有 !decided 守门，先行打开后自动成空转。

**未做（标出待主会话裁）**：诊断报告根因 1 的「附带」——load 门控与 warmVariantGate 对同一批 URL 的在途探针共享。本次未动：已完成结论本就经静态缓存共享（warm 写缓存、门控先查缓存），缺的只是「两路同时在飞」的去重；hasKey 先行打开后门控等待已消失，该去重的收益面收窄，是否再做请主会话定。

**验证观察点**：
- 带钥计划的起播汇总行「起播耗时：…门控 X」应从 2–3 秒长尾回落到 ≈0–50ms；不再出现门控段 1985/2454/2951ms 级长尾。
- 新日记行「变体审计：所选变体 #N … 自带密钥，不等探针结论先行打开（其余审计转后台）」出现，且其后仍有各变体的「变体审计：#N … → 加密/明文/未判定」审计行（证明探针转后台仍落账）。
- 「变体审计：检查超时，按已得结论处理」在带钥计划上不再出现。

## 根因 2①：startPreheat 的 .deferred 复位（StationFeed.swift，startPreheat 内 switch，≈1992–2011）

**改前**：attemptActivation 返回 .deferred（取址后撞闸门挂起/代次过期、装载没发出）时只 `break`：started 已置 true、shadowEngaged 仍挂着；闸门恢复的补预热钩子（onChange of gate.suspended）调 startPreheat 被 `!started` 守门挡死 → 影子僵尸，滑到只能整段冷激活（冷启动三次全中）。

**改后**：.deferred 分支走 releaseShadow 同口径清理——`releaseShadow(reason: gate.suspended ? "挂起暂缓" : "代次过期")`：摘影子身份、复位 started/session、retireCurrentLoad 作废装载、取消待重试（非「打开失败」不安排重试，靠闸门恢复钩子重跑）。闸门恢复时 startPreheat 的守门（isUpcoming && !started && !preheating && !suspended）全部放行，补预热真正重跑。

**验证观察点**：
- 冷启动首条/下一条再撞挂起时，日记出现「推荐流影子释放：挂起暂缓（《…》）」，且闸门恢复后能看到该条的「推荐流预热：《…》提前装载待命」重新发起、随后「推荐流影子预开：首帧就绪」。
- 旧形态（defer 后再无该条任何预热/影子行、滑到时整段「推荐流激活开始」冷激活）应消失。

## 根因 2②：reorderUpcoming 钉住紧邻条（StationFeed.swift，reorderUpcoming，888）

**改前**：当前条之后整段尾部全部参与洗牌（未看打乱在前、已看在后），index+1 被换人，已在预热的影子同秒被「已被滑过」释放（日记 4/4 次冷启动成对出现）。

**改后**：尾部先切出 `pinned = rest.prefix(2)`（index+1、index+2，即根因 3 的影子覆盖面）原位钉住不参与重排，其余照旧未看优先洗牌；结果 = head + pinned + 洗牌尾。重排日记行尾加「（紧邻 N 条钉住不换）」。

**验证观察点**：
- 「推荐流扩池重排」行带「紧邻 2 条钉住不换」；扩池重排与「推荐流影子释放：已被滑过」同秒成对出现的形态应消失。

## 根因 3：影子预开扩到 +1/+2（StationFeed.swift 单列一节）

**槽位结构**：影子不是集中式槽位池——每个 FeedCellView 自带一台 PlaybackEngine 与全套影子状态（shadowEngaged/shadowReady/shadowGeneration/重试记账），「槽位」即条目自身的候选身份。本次不新增任何集中结构，只扩候选面：
- 父视图新增 `isNextNextItem(_:)`（734，index+2 判定，与 isNextItem 同形），实例化时多传 `isNextNext:`（全仓唯一调用点已核）。
- FeedCellView 新增 `let isNextNext` 与计算属性 `isUpcoming = isNext || isNextNext`（927）。预热的全部发起/守门/释放点从只认 isNext 改认 isUpcoming：onAppear、onChange（改为 `onChange(of: isUpcoming)`）、gate.suspended 恢复补预热钩子、startPreheat 守门与其任务内守门、scheduleShadowRetry 两处守门。
- 两个影子各自独立走原有全流程：延迟 0.35 秒 → attemptActivation(autoplay:false) 静音装载 → watchShadowFirstFrame 轮询 → 首帧证据到手 freezeShadow 冻结（engine.pause + 静音钉死，此后不解码不耗电）→ shadowReady 待命。

**接管规则（不新造）**：用户落到哪条，哪条走既有 activateIfNeeded 接管路（先等在途 preheatTask 落地；started 且引擎不在 idle/failed → 摘影子身份、解静音、syncFromHistory、play()，落「推荐流影子接管：切换即播（等待 X 毫秒）」）。+2 影子随滑动先变 +1 时 isUpcoming 不变、无任何事件——影子不重开不释放、继续待命到接管。

**释放/顺延规则（全走既有口径）**：
- 候选位丢失（连滑跨过、滑回、被重排挤出 +2 之外）→ onChange(of: isUpcoming) else 分支：取消在途预热（轮 37 口径）+ releaseShadow("已被滑过")。
- 条目离场/内存警告 → 既有 releaseShadow("条目离场"/"内存警告")，两条影子各自响应。
- 打开失败 → releaseShadow("打开失败") + 每候选期一次退避重预开（scheduleShadowRetry，守门已改认 isUpcoming）。
- reorderUpcoming 钉人范围同步扩到 +1/+2（见根因 2②），扩池不再杀影子。

**已知口径变化（标出）**：+2→+1 滑近时不再触发 onChange(of: isNext) 旧有的 shadowRetryUsedForID 清零（候选期连续化）——在 +2 位已用掉的那次失败重试额度带进 +1 位，不额外多给一次。影响面仅「影子打开失败重试」的次数记账，不影响接管/释放。

**验证观察点**：
- 冷启动后应能同时看到两条不同剧目的「推荐流影子预开：首帧就绪」待命行（+1、+2 各一）。
- 正常逐条滑：每滑一条，新进入 +2 的条目出现「推荐流预热/影子预开：首帧就绪」，落点条出现「推荐流影子接管：切换即播」——接管行应从历史样本的 0 次变为常态出现。
- 连滑跨一条：被跨条目出现「推荐流影子释放：已被滑过」，落点（原 +2）走影子接管而非整段冷激活（无「推荐流激活开始：拉详情」全程行、或有也应被接管行取代）。

## 小修 A：暂停态误报加载超时（PlaybackEngine.swift，scheduleSoftwareLoadFallback，4183；新增闸 ≈4193–4210）

**改前**：2.2.13 的开火前真实状态核对（首帧证据/位置推进）只认「实际已起播」；用户手动暂停时（#42，17:46，位置停 12/111）心跳冻结、无帧无进度，核对必不通过，30 秒照样落锤 softwareKernelFailed「软件内核加载超时（30 秒没有开始播放）」。

**改后**：asyncAfter 到点、既有守门（代次/软件内核/phase == .loading）之后、真实状态核对之前，先过用户意图闸——`!intentToPlay`（引擎既有符号：play() 置真、pause() 置假，2428/5128/5143 已核）时落一行「软件内核加载兜底：30 秒超时撤销（用户已暂停）」并 return，不开火、不改 phase。真停滞（intentToPlay 为真却没帧）不经此闸，原核对与落锤路径分毫不动。恢复播放后装载若真卡死，装载期首帧看门狗（8 秒口径）仍在岗。

**验证观察点**：暂停态下不再出现「软件内核加载超时（30 秒没有开始播放）」；对应时刻应见「软件内核加载兜底：30 秒超时撤销（用户已暂停）」。

## 小修 B：首帧未到时解码重建够不着（PlaybackEngine.swift）

**改前**：2.2.13 的解码重建（handleSoftwareStall）只从 ready 后停滞触发；#43 的流从未到 ready——同链 7 次首帧超时 + 换变体 5 次、探针 206 正常、无 403，恢复链只会换变体/重解析，最终落失败页。

**改动三处**：
1. 新增链内计数 `firstFrameTimeoutsThisChain`（声明 2030），在 load() 的新链重置块与 decodeRebuildsThisChain 同处清零（2495）。
2. 新增证据函数 `firstFrameTimeoutDecodeEvidence()`（4868，紧邻 softwareStallIsDecodeStall）：ready 前没有缓冲可量，改用三路既有信号任一成立即算解码面——硬解错误计数 decodeErrorCount ≥20（FFmpegDiaryLogHandler 既有查询口，与 ready 后同口径；其内部计数即 hardwareDecodeErrorCount，对外只暴露 decodeErrorCount，已核 SoftwarePlayerView 1503–1531）；格式探针 probeVerdict.support == .supported（探针取流读文件成功，即日记「探针 206」一路）；回环代理仍在进字节（proxyLiveness 活跃且近 5 秒有字节）。
3. armFirstFrameWatchdog（5025）落锤处：先 `firstFrameTimeoutsThisChain += 1`；若软件内核 && 同链超时 ≥2 次 && decodeRebuildsThisChain < 2 && chainActiveElapsed ≤ 75 && 证据成立 → 解码重建：计数 +1、落定性日记、var reopen = currentRequest（currentTime > 1 时带当前位置）、刷新 lastProgressAt、startSoftwareKernel 同计划同位置重开（与 handleSoftwareStall 的重建动作逐字同口径），return 不进 handleFailure。不满足任一条件时走原落锤路径（日记文案与 handleFailure 调用逐字未动，解码风暴早退与代理延长两段也未动）。

**作用域裁定（按任务口径自行核实）**：decodeRebuildsThisChain 本就是链作用域——只在 load() 的 `!inRecoveryChain` 块重置，链内重开（恢复链/换核）不清零，ready 前后共用同一计数与 ≤2 上限，无需另加计数器。新计数 firstFrameTimeoutsThisChain 同放一处重置，口径一致。

**预算合规**：重建是链内动作，不消耗 recoveryAttempts；触发前先查 chainActiveElapsed ≤ 75（与 handleFailure 的总时限同一把尺）；重建上限与 ready 后共用每链 2 次；额度/预算/证据任一不满足即回原正式路径，75 秒/6 次的落页口径未动。

**未做（标出待主会话裁）**：「必要时强制软件解码」未做——全仓 grep 无既有的强制软解开关（无 videotoolbox/hardwareDecode 类旋钮，KSPlayer 选项面未暴露引擎级软解标志），新造标志属于自创机制；本次重建与 2.2.13 同口径（拆旧会话、新开会话，失效硬解会话随旧会话拆除）。若真机证明新开会话仍复用坏硬解会话，再议加软解标志。

**验证观察点**：
- #43 型场景（反复首帧超时、探针正常）应在第 2 次首帧超时处出现「起播首帧超时定性：同链第 2 次首帧超时，解码停滞（…证据…），重建解码会话（第 1 次，同计划同位置重开，不换节点）」，随后或出首帧恢复、或继续超时到重建额度用尽才回恢复链——不再是清一色「换变体/重取址」直落失败页。
- #47/#48 里 23:41 那类「首帧超时进恢复链、结果未知」的单次事件不触发重建（计数 <2），行为与旧版一致。

---

## 自查（swift_pre_push_check 六类 + 损坏扫描）

- 损坏签名：`guard!`、`)??`、`,!` 两文件零命中；`[a-z0-9]!` 仅 3 处既有强解包（PlaybackEngine 3166/3256/3357，未触碰的探针段），改动段零新增。两文件花括号/圆括号/方括号计数全平衡（977/977、1933/1933、265/265；372/372、588/588、87/87）。
- 引用核对（规则 6）：selected.hasKey（VariantAuditTarget 声明）、decide/evaluate/probeAllVariants、intentToPlay（2428/5128/5143）、decodeErrorCount（SoftwarePlayerView 1512）、probeVerdict/support（1021–1035、3871 先例）、proxyLiveness、chainActiveElapsed（5467）、startSoftwareKernel 签名（handleSoftwareStall 4899 先例）、FeedCellView 唯一实例化点（624）、releaseShadow/isUpcoming 全部 grep 到定义逐个核对。
- 六类：① 复杂表达式——新增均为浅层 guard/三元/字符串拼接，与既有日记拼接同形；② get-only 原地赋值——改动只赋 @State/存储 var（items、计数、状态位），isUpcoming 为只读计算属性从未被赋值；③ MainActor——新增代码全在既有隔离上下文内（引擎方法/既有闭包、View 方法与 onChange），无新并发边界；④ ViewBuilder 裸赋值——onChange 动作闭包非 ViewBuilder，改动段无视图构建内赋值；⑤ struct 内 [weak self]——StationFeed 新增代码无捕获列表，PlaybackEngine 为 class 且沿用既有 [weak self]；⑥ 关联值枚举 ==——probeVerdict.support 的 Support 是无关联值枚举且有同文件先例（3871），VariantVerdict 全程模式匹配未用 ==。
- 首次使用系统 API：无（全部为仓内既有符号），无需查官方文档。
