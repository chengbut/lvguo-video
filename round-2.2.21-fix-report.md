# 绿果视频 2.2.21 修复报告

日期：2026-12-07。范围：A 界面重排（用户亲口定）+ B 播放页退后台小窗死亡 + C 历史同步时间。
只改代码，不推送、不打包、不做静态自查（由总理大主管复查）；版本号未动。

改动文件（12 个代码/文档文件 + 本报告；无新增 Swift 文件，project.pbxproj 未动）：

| 文件 | 组 |
| --- | --- |
| `ios-native/LvguoNative/Views/HistoryView.swift` | A1、A3 |
| `ios-native/LvguoNative/ContentView.swift` | A1、A4 |
| `ios-native/LvguoNative/LvguoNativeApp.swift` | A4 |
| `ios-native/LvguoNative/Data/AppSettings.swift` | A4 |
| `ios-native/LvguoNative/Views/SettingsGroupViews.swift` | A4 |
| `ios-native/LvguoNative/Views/MineView.swift` | A2 |
| `ios-native/LvguoNative/Views/ResourcesView.swift` | A2 |
| `ios-native/LvguoNative/Player/SoftwarePlayerView.swift` | B2、B3 |
| `ios-native/LvguoNative/Player/PlaybackEngine.swift` | B1（计时） |
| `ios-native/LvguoNative/Player/PlayerView.swift` | B3 |
| `ios-native/LvguoNative/Data/Stores.swift` | C1 |
| `module-profile-spec.md` | C2 |

---

## A. 界面重排（用户 2026-12-07 13:52 亲口定，13:54 确认「历史签页还在全部显示」）

### A1. 底栏 2 号页签「资源」→「收藏」

- `Views/HistoryView.swift:41-46`：新增初始化参数 `lockedFavoritesOnly: Bool`（默认 `false`），`init(lockedFavoritesOnly: Bool = false)`。锁定模式只显示收藏、不分来源、没有开关。
- `Views/HistoryView.swift:52`：锁定模式下不渲染来源分段控件（文件记录没有收藏标记，切来源就不再是「只显示收藏」）。
- `Views/HistoryView.swift:69`：`navigationTitle` 按模式显示「收藏」/「历史」。
- `Views/HistoryView.swift:164`：收藏过滤改认 `lockedFavoritesOnly`（与按源筛选叠加生效）。
- `Views/HistoryView.swift:285`：锁定模式空态文案「暂无收藏……在详情页点星标收藏。」（不再提已删的开关）。
- `ContentView.swift:55`：底栏 2 号位改放 `HistoryView(lockedFavoritesOnly: true)`，tabItem「收藏」`star.fill`，tag 仍为 2。**页签序号未动**（0 首页、1 历史、2 收藏、3 下载、4 我的）。
- 旧调用点 `ContentView.swift:27`、`Views/MineView.swift:92` 的 `HistoryView()` 不传参，默认 `false`，行为不变。

验收点：点底栏「收藏」只看到带星标的剧，没有「只显示收藏」开关，没有来源分段；点「历史」看到全部。

### A2. 资源页移进「我的」（moduleLoginSection 与「外观」之间）

- 先确认：`Views/ResourcesView.swift:31` 自带 `NavigationStack`（内还有两个 sheet 里的 NavigationStack）。若用 MineView 的 `entry` helper（NavigationLink）嵌套，内栈会成为导航根、返回按钮被吞——**不能走 NavigationLink**。
- 包法：`Views/MineView.swift:35` 新增 `@State showResources`；`:45-52` 用新增的 `buttonEntry`（见下）在 moduleLoginSection 与「外观」之间加资源入口行（图标沿用底栏旧图标 `square.stack.3d.up.fill`，副标题「站源模块与文件源管理」）；`:145-149` 用 `.fullScreenCover(isPresented: $showResources)` 呈现 `ResourcesView(onDismiss: { showResources = false })`。
- `Views/ResourcesView.swift:33`：新增 `var onDismiss: (() -> Void)? = nil`（默认 nil，底栏旧调用不受影响——本轮已无底栏调用，唯一调用点在 MineView）；`:166-172`：只在 `onDismiss` 给了时在自有导航栏右侧挂「完成」按钮。
- `Views/MineView.swift:179-233`：`entry` 的行外观抽成共用 `entryLabel(icon:title:subtitle:)`，`entry` 与新增 `buttonEntry` 共用同一套玻璃行，只差外层是 NavigationLink 还是 Button。原有 7 处 `entry` 调用未改语义。

验收点：「我的」里登录区下方、「外观」上方出现「资源」行；点开是完整资源页（模块/文件源、添加入口、首页展示设置都在）；右上角「完成」关页回「我的」；资源页内的添加模块/添加文件源 sheet、登录页 sheet 照常工作。

### A3. 历史页去掉「只显示收藏」设置

- `Views/HistoryView.swift`：删 `@State favoritesOnly` 与 `favoritesToggle` 开关行（原 ~214 行附近）、删 `body` 里的开关行与 `.animation(..., value: favoritesOnly)`；过滤改认 `lockedFavoritesOnly`（A1）；空态文案两处同步改掉——锁定模式「在详情页点星标收藏。」、历史模式不再提开关（原 292 行「关掉『只显示收藏』看全部历史」已删）。
- 全仓 grep 确认：`favoritesOnly` / `favoritesToggle` 零残留；「只显示收藏」只剩注释里的说明文字，无界面文案。

验收点：历史页签恒显示全部，无开关；收藏页签只显示收藏，无开关；两处空态文案都不提已删的开关。

### A4. 进应用显示页开关

- `Views/SettingsGroupViews.swift:243`：外观设置页「在主页底栏显示历史」下方新增开关「打开应用时显示收藏页」，副标题「打开后进应用直接显示收藏页，关闭则显示首页」，绑 `$appearance.launchOnFavorites`。
- `Data/AppSettings.swift:229`：`AppearanceStore` 新增 `@Published var launchOnFavorites: Bool { didSet { save() } }`（默认关 = 首页）；`:275` 读盘（缺字段默认 false，旧版 appearance.json 兼容）；`:306` 写盘进 appearance.json。**必须落盘**：走现有 `save()` 同步写文件，与 historyTab 等字段同一机制。
- `ContentView.swift:8-19, 28-38`：`TabSelectionStore` 新增 `init(initial:)`；`ContentView` 新增 `init(initialTab: Int = 0)`，`StateObject` 在首帧前就带着正确值创建。
- `LvguoNativeApp.swift:71`：`ContentView(initialTab: appearanceStore.launchOnFavorites ? 2 : 0)`。
- 首帧无闪烁的依据：`AppearanceStore.init(dataDirectory:)` 在 init 里同步读 `appearance.json`（`AppData.readJSONDictionary`），App 的 `@StateObject appearanceStore` 在 body 渲染前已带持久化值；初始页签只在启动时读一次，运行中改开关下次启动生效（不中途跳页）。

验收点：开关开 → 杀进程重进，首帧即收藏页（不闪首页）；开关关 → 首帧即首页；开关状态杀进程后仍在。

---

## B. 播放页退后台小窗死亡（用户在播放页退后台时复现）

### B1. 根因定位（已证实，见下；先定位后动手）

**`proxy.player == nil` 不是本轮黑小窗的机制（已证实排除）。** 三条证据：

1. KSPlayer 2.3.4 源码（`KSPlayerLayer.swift`，`url` 的 didSet）：同类型重设只走 `stop()` + `player.replace(url:options:)`，不新建 player；且应用强制 `KSOptions.firstPlayerType = KSMEPlayer.self` + display=.plane，所以重建/软解升级都不会释放 player。
2. `PlaybackKeepAlive` + 延迟销毁：PlayerView 的 onDisappear 只有在两个小窗桥都不活动时才 `engine.shutdown()`；小窗激活期间引擎与 player 都被持有。
3. 日记 #76 时间线：失败页 13:50:13.2 落下时小窗启动是「延迟补启」随后在 13:50:13.4 被作废——13:50:42 截图里的小窗是**一条已死链的僵尸**，不是 player 被提前释放。

**真正机制（已证实）：KSMEPlayer 自己的 timeRange 答案在重开/失败窗口里变无限。** 每次重建换址窗口（`layer.set` → `stop()` → `player.shutdown()` → `replace`：旧 item 已卸载、新 item 时长未知）与终局失败后，内核报的时长都是无限；`SoftwarePiPPlaybackDelegateProxy.pictureInPictureControllerTimeRangeForPlayback`（`Player/SoftwarePlayerView.swift:139`）旧代码把「无限」显式当可用（`duration.isIndefinite || duration.seconds > 0`）原样转发给系统，iOS 见无限区间即把小窗判为直播流——挂「直播」角标、中央变停止方块、无进度条。**黑画面**是同一根的另一面：player 已停解码，tap 再无新帧（pixelBuffer 为 nil），小窗停在最后一帧/黑帧上。

**#76 新异常的两条（补充证据，一起查过）：**

- 「起播耗时：首帧 537819ms」：**计时起点没冻住（已证实）**。`stageKernelOpenAt` 在 `noteKernelOpenStarted`（`Player/PlaybackEngine.swift:5268`）里「同代次内换内核重开不覆盖首个打开点」，回前台时从不重定基；而链时钟早已在 `noteAppForegrounded` 里扣除后台挂起（只移 `lastProgressAt`）。《携药艺扎根云雾寨》·1 约 13:39 打开内核、横跨后台挂起、13:48:20 回前台后才渲染首帧，墙钟段把 ~9 分钟挂起全算成起播耗时。修法见 B1 计时。
- 「首帧已渲染（视图状态：window 无）」：**已诊断、无需改动**。首帧时刻渲染面尚未进 window；已有的重挂自愈 13:48:24.9 即「软件视图重挂自愈」已把它修好。**它不是小窗黑屏的原因**——小窗帧来自 tap 的 pixelBuffer，与面进没进 window 无关。

**B3 flush 根因（已证实：无可钉死的单点，梯子本身已兜住）：** #73–#77 全窗：flush 失败 17 次、窗内恢复 14 次、**终端「帧旁路已停用」0 次**。2.2.18 的三级梯子（flush → 重建管线 → 停用）每一次都走完了结论，没有一次静默。flush 失败与后台切换强相关（如 #76 13:46:19.2 在 22s 后台挂起后立即失败），但没有一条证据指向梯子之外的单一根因（层状态、时间基 0.00/1.50 跳变都是失败的伴随现象，不是可修的因）。结论：持续黑小窗是僵尸小窗问题（B1/B2），不是层故障——本轮不硬凑 flush 修法，修的是僵尸本身（B3）。

**软解兜底不是 B 组的答案（已证实）：** 累计触发 4 次，救回 1 次（#74《双时空超市将军你的货到了》首帧 8945ms）、未救回 2 次、1 次未决（#69 第二例）。B 组的修法不依赖软解。

### B1 计时修复：回前台重定基

- `Player/PlaybackEngine.swift:5941`（`noteAppForegrounded` 的 `suspended > 0` 分支内，与 `lastProgressAt` 后移同一口径）：`loadStartedAt` / `stageGateDecidedAt` / `stageKernelOpenAt` 按挂起秒数后移；只在 `!startupTimingLogged` 时做（汇总已落行就不再动已写出的数字）。

验收点：再出现「打开内核 → 退后台 → 回前台才出首帧」的链，起播耗时各段不再含后台挂起时长（不再出现 537819ms 这类数字）。

### B2. 无限区间兜底（`Player/SoftwarePlayerView.swift`）

- `:107`：代理新增 `lastFiniteDuration: TimeInterval?`——最近一次见到的有限总长。
- `:139-201`：`pictureInPictureControllerTimeRangeForPlayback` 重写分发：
  - player 为 nil 时：有最近有限总长 → 回有限区间（起点 0、该总长）；从未见过有限值 → 仍回无限（真直播或从未装载）。
  - player 存在时：有限正值（且有限大）原样转发并记为最近总长；无效/零/无限 → 先取 `player.duration`，再取 `lastFiniteDuration`，都没有才回无限（并落日记「无已知总长，仍回无限区间」）。
  - 旧的「无限当可用原样转发」分支已删；替答日记文案与旧版同口径（「桥以总长 X 秒替答」），只落首条。
- `isPlaybackPaused` 的 nil 分支同步检查过：**不改**。player 为 nil 时回 `true`（已暂停）是安全默认——带进度条的暂停态小窗是对的；截图里的停止方块来自「直播」判定（无限区间），不是 paused=true。修掉无限区间即修掉方块。

验收点：播放页退后台 → 小窗带进度条、不挂「直播」；点播流在任何重开/失败窗口里都不应再出现无限区间（除非从未装载过）；真直播（从未有过有限总长）仍回无限。

### B3. 终局失败关掉僵尸小窗

- `Player/SoftwarePlayerView.swift:815`（`SoftwarePiPBridge.stop()`）：除原有 `clearSceneDeferredStart()` 与 `controller?.stopPictureInPicture()` 外，一并取消待启动与自动重试——`pendingStart = false`、`pendingWatchdog` 取消置 nil、`autoStartRetryWork` 取消置 nil。停就是停，已登记的待启动不许在死流上补启。`stop()` 的唯一旧调用方是 `forceStopForReplacement`（旧会话替换清理），取消待启动在那里同样正确。
- `Player/PlayerView.swift:1502-1515`（PlayerPage 的 `.onChange(of: engine.phase)`，`phase == .failed` 分支，`clearEpisodeCard()` 之后）：`softwarePipBridge.isActive` 时落日记「终局失败关小窗：失败页已落，停止活动中的软件小窗」并 `softwarePipBridge.stop()`。链已走完预算落失败页，流已死，活动中的小窗再留着就是黑屏僵尸；待启动/延迟补启由 `stop()` 一并取消。
- 只覆盖软件内核小窗：系统内核小窗是 AVPlayer 原生，item 失败时系统自己停，不改。

验收点：播放页退后台 → 小窗带画面出现、不挂「直播」、声音继续；点小窗回来 → 页内恢复续播、无双声道；失败页落下后小窗随之消失（不再留黑屏僵尸挂「直播」）；失败后不再出现延迟补启开出的新小窗。

---

## C. 历史同步时间

### C1. 解析读时间字段（`Data/Stores.swift`）

- `Data/Stores.swift:535`：`ModuleHistorySync.entries` 里 `entry.updatedAt = Self.syncedDate(item: dict) ?? Date()`——有时间用模块的，没时间继续用同步时刻兜底。其他字段逻辑未动。
- `Data/Stores.swift:546-565`：新增 `syncedDate(item:)`——优先 `updatedAt`（ISO 8601 字符串，用现有 `AppData.parseISODate`，非字符串/非法时回 nil）；其次 `timestamp`（秒级 epoch，数值或数字字符串；JS `Date.now()` 式毫秒值自动除以 1000，阈值 40 亿秒约 2096 年）；非法/缺失回 nil。

验收点：模块给时间后同步，历史顺序按模块的观看时间排（不再 491 条全是同步时刻）；模块不给时行为与旧版一致；`timestamp` 给毫秒也不排到 50000 年。

### C2. 字段约定写入 `module-profile-spec.md`

- `:67-79`：新增「观看时间（2.2.21 新增）」一节——`updatedAt` ISO 8601 优先、`timestamp` 秒级 epoch（毫秒也认，宿主自动除以 1000）、都不给用同步时刻、非法按没给处理。
- `:89`：同步改掉已过时的「历史页默认只显示收藏」——现为「历史页显示全部，收藏在底栏「收藏」页签（只显示收藏）」。

---

## 已证实 vs 未决

**已证实（代码/日记/KSPlayer 源码三方对上）：**

- B1：`proxy.player == nil` 不是黑小窗机制；无限 timeRange 是直播角标 + 停止钮的直接原因；537819ms 是起播计时未扣后台挂起；「window 无」首帧已有自愈、与小窗无关；flush 失败在 #73–#77 全窗都有梯子结论、无终端停用。
- 2.2.17 的链级解码定性已在 #76 真实失败页上验证（「视频解码停滞（硬件解码会话失效），自动恢复未成功。」13:50:13.2）。
- A4 首帧正确的机制前提：`AppearanceStore.init` 同步读盘。

**未决（须真机/新日记验证，CI 编译不能证明）：**

- B 验收全套：播放页退后台小窗带画面、无「直播」、声音继续、点回续播、无双声道；失败页落后小窗消失。日记里可看的新行：「小窗回放查询：……桥以总长 X 秒替答」「终局失败关小窗：失败页已落，停止活动中的软件小窗」，以及不再出现「直播」角标对应的无限区间回退。
- A 验收全套：收藏页签只显收藏无开关；资源页在「我的」里可开可关；历史页签恒显全部无开关；启动开关开/关首帧即对应页。
- C 验收：模块给 `updatedAt`/`timestamp` 后，同步进来的条目按模块时间排序（须模块侧先给字段；宿主侧已接好）。
- 软解兜底第二例（#69）仍无后续；单变体 403 等待阶梯（10/15/20/25）仍无日记证据；2.2.19 启动闪退的连续冷启动验收仍未决（#72 一次双启动无法定论）。

## 未改动 / 显式留白

- 未碰 `module-config/`（不存在，也未新建）；未动版本号；未动 LICENSE；未动 `project.pbxproj`。
- 未改 `isPlaybackPaused` 的 nil 分支（已检查，true 是正确默认）。
- 未改 flush 三级梯子本身（#73–#77 证明它已兜住；无可钉死的单点，不硬凑）。
- 未改系统内核小窗（AVPlayer 原生行为）。
- 未动 feed 后台（C1 项，独立大轮）、播放控件修复、季选择器；均不在本轮范围。
- B2 的 `lastFiniteDuration` 只记最近有限总长，不持久化、不跨链复用（新链第一次查询前若内核已有总长，优先用内核的）。
