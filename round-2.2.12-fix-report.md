# 2.2.12 修复报告

取材：2.2.11 真机日记 issue #33（2026-12-05 02:02:08–02:11:51，失败自动，504 行，绿果 2.2.11(46)，《修仙五百年，地球才过一个暑假》第 91–99 集连续播放；全文未落本地，以任务所附逐字摘录 + 日记巡查水位注记为准）。只改本地 2 个文件，未推送、未改版本号。

---

## 问题一 定性：播完反判失败，落失败页

### 事件链（日记逐字）

第 99 集 02:10:30.4 切集影子接管、首帧 3ms，66 秒健康播放至 02:11:36.6 `playedToTheEnd`（位置 98.9/99）；02:11:37.8 时间基速率→0；13.8 秒零日志；02:11:51.6「软件内核失败（网络类）：软件内核画面长时间没有进度」→ 同秒「恢复链已达总时限 75 秒，停止重试落失败页」→ 失败页。

### 根因 A：停滞检测在已播完的流上开火

软件内核停滞判定有两处，都只看「意图播放 + 已就绪 + 位置 10 秒不动」，不知道流已结束：

- 进度回调内（PlaybackEngine.swift，`noteSoftwareProgress`）：`intentToPlay && phase == .ready && !softwarePipActive && 今 - lastProgressAt > 10` → `softwareKernelFailed("软件内核画面长时间没有进度")`。
- 独立看门狗（`armSoftwareStallWatchdog`）：每 5 秒自查一轮、不依赖进度回调，同口径开火——02:11:51.6 正是它开的火：末次进度 02:11:36.6，5 秒刻度 41.6（5.0 秒，不触发）、46.6（10.0 秒，`> 10` 不成立）、51.6（15.0 秒，触发），与日记分秒不差。
- 系统内核同病：`tick` 里 `intentToPlay && phase == .ready && !recovering && 今 - lastProgressAt > 10` → `handleFailure(reason: "position_stalled_20s")`；周期观察者在播完后照常回调、位置冻结，10 秒后同样开火。

`noteSoftwareEnded()`（软件内核播完入口）与 `AVPlayerItemDidPlayToEndTime` 观察者（系统内核播完入口）都不改 `phase`（仍 `.ready`）、不改 `intentToPlay`（仍 true）、不设任何「已结束」状态——播完后的冻结位置与真卡死在判定条件上完全相同。`noteSoftwareEnded` 之后 `onEnded?()` 本应触发切集；但第 99 集是最后一集（见根因 C），切集无动作，播放页就停在已播完的流上，15 秒后被停滞检测判死。

### 根因 B：75 秒预算被健康播放耗尽，首个失败零重试

`chainStartedAt` 只在两处重置：`load()`（非链内重开时）与 `recordChainSuccessIfNeeded`（**一次性的**首次成功：`chainSuccessRecorded` 置位后永不再推，`load()` 的 `!inRecoveryChain` 分支内才清零）。第 99 集：装载 02:10:30.3 → 首次成功约 02:10:31.5（位置越过起点 1 秒）把起点推到该刻 → 此后再无重置。02:11:51.6 开火时链龄 ≈ 80.1 秒 > 75，`handleFailure` 的总时限分支直接 `failNow`，一次重试都没有。

这是 2.2.6 线 5 修 2 明确要治的形态（「长播放中途出故障时链龄早已超过 75 秒、首个失败即撞总时限零恢复机会」），但该修只推一次起点：对 99 秒的集子，首次成功后健康播放 66 秒就把预算吃光。预算的本意是「失败/恢复耗时上限」，不是「健康播放时长上限」——起算点错了，数值本身没错。

### 根因 C：第 99 集是最后一集，播完无下一集可进

会话的 `canNext` 由集数表维护（StationFeed.swift:197、DramaDetailView.swift:674 等四个会话工厂口径一致：`canNext = index < chapters.count - 1`；`onNext` 在越界时回 nil）。`prefetchNeighborEpisodes`（PlayerView.swift）只在 `canNext` 时才预取/影子预开下一集——第 99 集播放期间全窗无任何 ep 100 的取址/影子行，与 `canNext == false` 一致。播完时 `onEnded → switchEpisode → session.onNext` 回 nil，`applySwitched(nil)` 只弹 toast「下一集加载失败」（`showToast` 不写日记，故 15 秒零日志），页面停在已播完的流上。

「已播完还是有下一集」的判定：日记无集数表总数，无法从日记直接读 `chapters.count`；但三点联合指向最后一集——① 全窗无 ep 100 取址/影子/失败行（若有下一集且取址失败，应有取址行或 `session.lastError`）；② `canNext == false` 时预取链全程静默，与观测一致；③ 若 `canNext` 为真而取址失败，播完后应走「下一集加载失败」toast 而非停滞检测——本轮修复对两种情形同等成立（见推演），不依赖该判定。

### 不修的判断

75 秒数值、6 次上限、轮换规则、403 零退避、解码风暴早退、2.2.9 装载作废语义、2.2.10/2.2.11 档位与守卫：全不动。`#25` 实证死主机可自行恢复（2.2.11 定性），本轮同样不提前收尾。

---

## 问题二 定性：播放页日志每 5 秒刷一条、标题恒错

### 是日志误记，不是真重建

「播放页已创建」唯一落点在 `PlayerPage.init`（PlayerView.swift:601，原）。SwiftUI 里父视图每次重算 body 都会重建 `PlayerPage` 结构体、重跑 `init`——`init` 里的日记副作用每次都被执行。驱动链逐段坐实：

1. 播放页引擎每 5 秒调一次 `onProgress`（软件内核 `noteSoftwareProgress` 内 `lastProgressCallbackAt > 5` 节流；系统内核 `tick` 内 `progressTick % 10 == 0`）。
2. `session.onProgress`（DramaDetailView.swift:681 / StationFeed.swift 工厂）→ `historyStore.record(entry)`。
3. `HistoryStore.entries` 是 `@Published`（Stores.swift:526），每次 `record` 都重新赋值发布。
4. 详情页（DramaDetailView.swift:26）以 `@EnvironmentObject` 观察 `historyStore` → 每 5 秒重算 body → `.fullScreenCover(item: $playerLaunch)` 内容闭包重跑 → `PlayerPage(request: launch.request, …)` 重新 `init` → 日记行。

周期 5.0 秒、换集时相位漂移（onProgress 节流以各集进度回调为锚），与观测一致。

**不是真重建**：页面若每 5 秒真重建，`@StateObject engine` 会被重建、播放每 5 秒重开——实际全窗播放连续（8 集影子接管 4–65ms、心跳连续、集集正常切集）。真重建的反证成立。

### 标题 ·49 的来源

详情页 `.fullScreenCover(item: $playerLaunch)` 传入的 `launch.request` 是用户点开时那一集的已解析请求，标题在解析时定型为「剧名 · 集数标签」（StationFeed.swift:320：`"\(drama.title) · \(chapters[index].episodeLabel)"`）。用户在 ep 49 时点开详情页进播放页，之后 50 集靠页内 `switchEpisode` 连播——`currentRequest` 随集更新，但结构体 `request` 永远是打开那一集的请求。126 行重复的都是打开时刻的旧标题。

---

## 改动

### 修复一：播完即终局，停滞判定跳过已播完的流（PlaybackEngine.swift）

- `:2165`：新增 `private var playbackEnded = false`（声明）。
- `:2483`（`load()`）：`inRecoveryChain = false` 之后无条件清零——新装载一律不带旧终局（链内重开亦然）。
- `:4460` 起 `noteSoftwareEnded()`：守卫加 `!playbackEnded`（重复的结束回调去重，不许连播两次）；提前结束分支不变；真播完路径在 `onEnded?()` 前置 `playbackEnded = true`。
- `:6139` 起 `AVPlayerItemDidPlayToEndTime` 观察者：提前结束分支不变；真播完路径在 `onEnded?()` 前置 `self.playbackEnded = true`（与软件内核同口径）。
- 三处停滞判定各加 `!playbackEnded`：进度回调内（:4570）、独立看门狗 `armSoftwareStallWatchdog`（:4753）、系统内核 `tick`（:5941）。
- `:5049` 起 `seek(to:)`：清零——播完后拖回片头/片中是重看，恢复停滞判定（`play()` 不清零：在片尾点播放不移动位置，清了会立刻再判卡死）。

### 修复二：链时钟随健康播放续命（PlaybackEngine.swift）

- `noteSoftwareProgress` 位置推进块（:4517 起）与 `tick` 位置推进块（:5930 起）：`time/position > lastPosition + 0.25` 时，若 `phase == .ready`，`chainStartedAt = Date()`、`chainSuspendedTotal = 0`、`chainSuspendedSince = nil`。
- 口径：75 秒预算从此只计「自末次健康进度起的失败/恢复耗时」。`recordChainSuccessIfNeeded` 的一次性成功重置保留（无害冗余）；**恢复预算（次数）不随进度清零**，仍只在首次成功时清零——位置推进 0.25 秒就清次数的话，抖动流（播 2 秒、卡 10 秒循环）可无限重试；次数上限 6 次仍是第二道 bound。
- 不动：75 秒数值、6 次上限、预算检查点（`handleFailure` 总时限分支、重取址档位、`recoveryChainActiveWithinBudget` 均沿用 `chainActiveElapsed`，语义自动跟进）。

### 修复三：末集/首集播完提示，不再报「加载失败」（PlayerView.swift）

- `:1947` 起 `switchEpisode`：`switching` 置位前按 `canNext`/`canPrevious` 分流——下一集不存在弹 toast「已经是最后一集」，上一集不存在弹「已经是第一集」（两句均为页内既有文案，见滑动切集提示 :2640 处）；取址失败（`canNext` 为真但 `onNext` 回空）仍走旧路（`session.lastError` 或「下一集加载失败」）。
- 推荐流 `advanceEpisode`（StationFeed.swift:2152）未动：该处无 toast 通道；播完标记已堵住失败页，末集播完只停在末帧——与本轮 diary 场景（播放页）无关，留待后续轮次视需要再补。

### 修复四：播放页创建留痕只在真正挂载时记一次（PlayerView.swift）

- `:601` 起 `init`：删除日记行，改为注释说明（init 内不许有副作用）。
- `:626`：新增 `@State private var didLogPageCreated = false`。
- `:1320` 起 `.onAppear`：由 `.onAppear(perform: start)` 改为闭包——一次性标志 guard 内记「播放页已创建：《\(activeRequest.title)》」，再调 `start()`。标题取 `activeRequest`（`currentRequest ?? request`）：创建时刻 `currentRequest` 尚为空，用打开请求——它就是当前集；切集后 `currentRequest` 已更新，若页面重挂载，标题跟当前集走。
- 白屏二分定位仍成立：有本行 = 页面已挂载；无本行 = 卡在建页到出现之前（与 `start()` 的「播放页打开」成对）。

---

## 新口径下 #33 这一幕的推演

- 02:10:30.4 第 99 集切集接管、首帧 3ms；位置每推进一次链时钟就推到此刻——66 秒健康播放**不再消耗** 75 秒预算（开火时链龄≈0，而非 80 秒）。
- 02:11:36.6 `playedToTheEnd` → `noteSoftwareEnded`：`expected(99) - currentTime(98.9) = 0.1` 不触发提前结束 → `playbackEnded = true` → `onEnded` → `switchEpisode`：`canNext == false` → toast「已经是最后一集」，无取址、无重装。
- 02:11:37.8 时间基速率→0 之后：三处停滞判定全部被 `playbackEnded` 挡住，不再开火；02:11:51.6 无失败、无失败页。页面停在第 99 集末帧，toast 2.5 秒后消失。
- 若集数表实际有第 100 集且 `onNext` 取址失败：`canNext` 为真 → 走旧路取址 → 回空弹「下一集加载失败」；停滞判定仍被 `playbackEnded` 挡住，不落失败页——用户可手动重试/选集，同一修复成立。
- 若中途（如第 50 秒）真卡死：末次进度起算的链龄≈10 秒，恢复链有完整 75 秒 + 6 次预算，不再零重试落页。
- 日记变化：每 5 秒的「播放页已创建」消失，只剩挂载时一行（标题为打开时的集）；「画面长时间没有进度」不再出现在播完后。

---

## 六类自查结果（swift_pre_push_check）

改动文件：PlaybackEngine.swift、PlayerView.swift。

1. **类型检查超时类复杂表达式**：过。新增均为简单语句与布尔合取（`!playbackEnded` 单条件追加；`phase == .ready` 单条件）；无泛型推断、无长链式调用。
2. **get-only 属性原地赋值**：过。`playbackEnded` 为自有 `private var`；`didLogPageCreated` 为 `@State var`；`chainStartedAt`/`chainSuspendedTotal`/`chainSuspendedSince` 为既有自有 `var`；`canNext`/`canPrevious` 只读；`activeRequest` 只读。
3. **MainActor 隔离**：过。未新增并发上下文；引擎内改动均在既有方法体内，与周围代码同隔离；`.onAppear` 闭包与既有 `.onDisappear` 闭包同为主线程 View 上下文。
4. **ViewBuilder 闭包内裸赋值**：过。`.onAppear` 是修饰器闭包、非 ViewBuilder；`didLogPageCreated = true` 在 `if` 内，与既有 `.onDisappear` 内 `toast = nil` 类赋值同模式；未触碰任何 `var body` 构建代码。
5. **struct 内闭包 [weak self]**：过。未新增任何 `[weak self]`/`[unowned self]`；`.onAppear` 闭包不带捕获列表——PlayerPage 是 struct，沿既有口径（CI #88：struct 内不许 weak self），只用值捕获的 `activeRequest` 与方法 `start()`。
6. **首次使用系统 API 签名核对**：过。**本轮无首次使用的系统/C API**：`Date()`、`DiaryStore`、`showToast`、`activeRequest`、`canNext` 均为本仓既有。无需查 Apple 官方文档。

附加核对：新符号全部 grep 回定义（`playbackEnded` 声明 :2165、引用 8 处；`didLogPageCreated` 声明 :626、引用 2 处）；两文件 `{}`/`[]`/`()` 平衡差均为 0；损坏签名扫描（`guard!`、`)??`、`,!`）无命中；改动后逐段复读（load 清零、两处位置推进块、两处播完入口、三处停滞守卫、onAppear、switchEpisode）与设计一致。本机无 Xcode 未真编译，CI 仍是第一道真编译。

## 存疑点

1. **第 99 集确为最后一集的判定未 100% 锁死**：日记不带集数表总数。`canNext == false` 的推断依据是全窗无 ep 100 取址/影子/失败行 + 预取链静默；若模块集数表实际有 100 集以上且 `onNext` 取址失败，推演的第二分支仍成立（toast 走「下一集加载失败」，停滞检测不再误判），无需改修复。
2. **推荐流内播完末集无 toast**：`advanceEpisode` 无 toast 通道，本轮未动——末集播完只停在末帧（不再落失败页）。如用户在推荐流内播完末集反馈「没反应」，再补。
3. **片尾 outro 提前触发的 toast**：`skipOutroSeconds > 0` 时，末集片尾 `onOutroReached` 与播完 `onEnded` 会各弹一次「已经是最后一集」（间隔为片尾时长，toast 互相覆盖）。两次均为真话，未做去重。
4. **2.2.6 线 5 修 2 的一次性重置现为冗余**：`recordChainSuccessIfNeeded` 仍在首次成功时推起点 + 清次数——与本轮连续续命不冲突，保留不动（动它会改动恢复预算语义）。
