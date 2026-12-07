# 绿果视频原生版 2.2.18（build 53）修复报告

- 时间：2026-12-07（用户 10:00 亲口「你继续修吧」后开修）
- 证据：`~/workspace/goals/ipa/hidden_files/diary-watch.json` 的 #62/#63/#64 摘要（已读全）+ `round-2.2.17-fix-report.md`
- 改动文件（4 个，均在 `ios-native/` 内，未碰 `module-config/`）：
  - `LvguoNative/Player/PlaybackEngine.swift`（第 1、3 项）
  - `LvguoNative/Player/SoftwarePlayerView.swift`（第 1、2 项）
  - `LvguoNative/Data/Diary.swift`（第 3 项）
  - `LvguoNative.xcodeproj/project.pbxproj`（版本号 2.2.17/52 → 2.2.18/53，4 处配置全升）
- 未推送、未打包、未做静态检查（主代理两遍检查后再推）

---

## 1. 解码停滞重建不够力（最重）——重建耗尽后改 FFmpeg 软解兜底

### 证据

#63 证实：两条后台链各用满每链 ≤2 次重建上限仍无首帧，终局失败。这是解码停滞族第 6 次（#40/#43/#52/#56/#61/#63），特征高度一致：格式探针每次 206 MP4 正常、无 403、无硬解簇、地址没问题、就是不出首帧。其中九变体那条链轮换了 #1→#2→#4→#3→#6→#8 六个变体、跨两个 CDN 宿主，依然 0 首帧。

### 根因：重建只换一个变量，同路再试已被证伪

把 `handleSoftwareStall`（PlaybackEngine:5116 起）、看门狗重建分支（:5470 起）、`startSoftwareKernel`（:4202 起）、`openWithRouting`（:2791–2848）四处对下来，重建救不回这路停滞的原因是结构性的，不是次数不够：

1. **重建只换一个变量**：`startSoftwareKernel` 同代次、同计划、同 URL、同位置重开，唯一变化是全新的 KSPlayer 会话。解码器配置、解码路径、编码参数全部照旧。
2. **变体轮换也不是新变量**：九变体链已证明——同一编码换个 CDN 宿主，对解码面的停滞毫无作用。探针 206 正常说明取流、解复用前端都没问题，卡点在解码器拒绝出帧。
3. **换系统内核这条路被 CENC 堵死**：`openWithRouting` 把带 `cencKey` 的计划固定在软件内核（「系统内核没有 CENC 解密口」）；`handleSoftwareStall` 的耗尽分支强制 `.network` 进 `softwareKernelFailed`，直通 `handleFailure`，系统内核从未被尝试。且本族多为 CENC 加密流，换核也解不了密。
4. **日记无法区分解复用停滞与解码停滞**：同一 FFmpeg mov 解复用器、同一 probesize，两种停滞在日记里的形状相同。重建（新会话）对两者都只换了会话，没换解码器。

结论：**在重建上限内加次数、调等待都只是同路再试。第 6 次的证据已经判了这条路死刑。必须在上限耗尽后换一个此前从未换过的变量。**

### 方案：链级软解兜底（只兜一次，同一变体同一位置）

唯一尚未试过的变量是**解码器本身**：KSPlayer 的 `KSOptions` 有每实例可写属性 `hardwareDecode`（KSPlayer 2.3.4 源码核实：`AVFFmpegExtension.swift` 里 `options?.hardwareDecode ?? false` 为真才挂 VideoToolbox 硬解上下文，为假走纯 FFmpeg 软解；DeepWiki 配置系统页与 README 的 `open class KSOptions { public var hardwareDecode = KSOptions.hardwareDecode }` 一致）。VT 硬解对非标准流直接拒解、且拒解时不留可恢复的帧；FFmpeg 软解容忍度高，是本族唯一合理的下一变量。选软解而不是「强制换变体/重取址」的原因：#63 九变体链已证明换变体无效，重取址拿回的还是同一编码的同一流。

改动（PlaybackEngine.swift + SoftwarePlayerView.swift）：

- `PlaybackRequest` 新增 `forceSoftwareDecode` 标记（PlaybackEngine:51，默认 `false`；`withVariant` 按值复制保留，恢复链换变体也不丢）。
- 链级标记 `chainForceSoftwareDecode`（:2120），`load()` 重置块清零（:2634）、播成功时清零（:4922），与 `chainDecodeStallEvidence` 同生命周期。
- 新函数 `escalateToSoftwareDecode(reason:current:)`（:5198）：置位链标记、落兜底日记行、同变体同位置（`currentTime > 1` 时续播位置）调 `startSoftwareKernel` 重开，并复用 `logDecodeRebuildRearmed()`（看门狗重新武装、加载兜底重新计时——兜底重开也是新会话，衔接语义与重建相同）。
- `startSoftwareKernel` 内，在影子接管/代理分支之后、`softwareRequest = routed` 之前应用标记（:4289）：`if chainForceSoftwareDecode { routed.forceSoftwareDecode = true }`。位置是关键：接管会把 `routed` 换成影子请求，代理分支会改地址与头，标记必须落在两者之后才能覆盖本链后续**一切**软件内核打开（重建、恢复重载、影子接管）。
- `makeOptions(for:)` 内应用（SoftwarePlayerView:1886）：`if request.forceSoftwareDecode { options.hardwareDecode = false }`。只关本次打开的实例，不动 `KSOptions` 全局默认；`softwareRequest` 是 `@Published`，`startSoftwareKernel` 赋值后表面经既有通路重建选项（三个调用点 :2066/:2197/:2628 全走 `makeOptions`）。
- 两个触发点（重建上限耗尽时才兜，不动 ≤2 次重建的既有语义）：
  - `handleSoftwareStall` 耗尽分支（:5148）：`isDecode && !chainForceSoftwareDecode && chainActiveElapsed <= 75 && currentRequest != nil` 时兜底并 `return`，否则走原「回既有恢复链收口」。
  - 首帧看门狗落锤处（:5485 起）：重建分支之后、落锤文案之前，条件同上另加 `firstFrameTimeoutsThisChain >= 2`、`decodeRebuildsThisChain >= 2` 与解码证据非空；命中时先把证据记入 `chainDecodeStallEvidence` 再兜底。
- 护栏：链内只兜一次（`guard !chainForceSoftwareDecode`）；链龄超 75 秒不兜（总时限即将收口，再开也来不及出首帧，直接走原落锤路径）；软解也停滞则落回原路（`softwareKernelFailed` → 恢复链 → `failNow`），不无限兜底；不按源记忆软解（范围外，记为后续观察项）。

### 为什么这样能救这路停滞

重建、换变体、重取址都只换「会话/地址」，解码器始终是同一台 VT 硬解；软解是第一次换解码器本身。VT 拒解的非标准流，软解有大概率能出帧；即使是解复用器停滞（日记无法排除的另一半可能），软解重开也附带了全新解复用会话，且兜底行的计数会让下一轮日记直接区分——若软解出帧，证实解码器假说；若软解仍无首帧且探针仍 206，则指向解复用/封装面，下一步该动 probesize/analyzeduration 或换解复用策略。

### 日记验收

- 出现「解码停滞软解兜底：重建上限已用满仍无首帧，改 FFmpeg 软解重开同一变体（…；链内首帧超时 N 次 · 解码重建 2/2 次）」后，同一链随后出现首帧（起播汇总/首帧耗时行）或 `playedToTheEnd`，即兜底救回。
- 出现兜底行后仍终局失败，且失败行是解码类（非网络类），即软解也救不回——下一步按「解复用面」查，不再加码重建。
- 正常链（重建 ≤2 次内恢复）不应出现兜底行；`chainForceSoftwareDecode` 不得跨链残留（成功/新装载即清零）。

---

## 2. 小窗自有层 flush 失败无后路（第 5 次）——三级恢复梯子

### 证据

#64：21:03「软件内核小窗自有层 flush 后未恢复渲染（当前状态：未知）」×2，之后窗内再无小窗行、恢复结果无结论。这是该族第 5 次（#44/#51/#52/#57/#64）。

### 根因：`recoverLayerIfFailed()` 只有一次 flush，没有梯子

`SoftwarePlayerView.swift:1211`（`SoftwarePiPFrameTap`）：

- 层 `.failed` 时只 flush 一次；10 秒仍 failed 只记一行「仍未恢复」，之后每拍直接放行、不再尝试——层若持续 failed，小窗永久冻结到会话结束。
- 层离开 `.failed` 却停在 `.unknown` 时（#64 的形状），2.2.13 只补了一行结果就撒手：`failedFlushOutcomeLogged = true` 后不再观察、不再重试。#64 当时用户已暂停、无新帧，层连被重新测试的机会都没有。
- `start()` 不清 `failedFlush*` 状态，上一次失败事件的状态会漏进新会话（本轮顺带修）。

### 方案：同一失败事件内三级梯子，层对象不换

- ① 层 `.failed` → flush 一次，10 秒观察（首行文案沿用原行「软件内核小窗自有层状态 failed，已 flush 尝试恢复」）。
- ② 10 秒仍 `.failed` → **软重建渲染管线**（新函数 `rebuildRenderPipeline()`，:1312）：再 flush 一次＋换新 `CMTimebase`（`controlTimebase` 重新赋值）＋清 `formatDescription`/`formatKey`（下一帧重建格式描述）＋时间线重锚（`timelineBroken = true`、`anchored = false`、`lastPTS = -1`、`lastFramePointer = nil`）。再观察 10 秒。
- ③ 仍未回到 `.rendering` → 落终局结论行「软件内核小窗自有层重建后 10 秒仍未恢复（状态持续 failed），帧旁路已停用」，置位 `pipLayerDead`：tick 静默放行，不再往死层里入队（`enqueueSampleBuffer` 进死层只会刷错误），也不刷屏；层日后自行回到 `.rendering` 时记一行「已恢复渲染（停用后自行恢复）」并清除停用标记。
- 未知态同理：flush 后层停在 `.unknown` 时继续进帧（未知层靠新帧才可能回到渲染，停喂反而断了恢复路），满 10 秒同样走软重建梯子，重建后又 10 秒仍未渲染则终局停用并落结论行。2.2.13 的「flush 后未恢复渲染（当前状态：未知）」行原文保留，首次进入未知态时记一次。
- 每一步只记一行结论；状态（`failedFlushActive`/`failedFlushOutcomeLogged`/`failedFlushRebuildDone`/`pipLayerDead`/`failedFlushStartedAt`）只在回到 `.rendering` 或 `start()` 重起时清零（`start()` 新增复位，:1063 起）。

**为什么不换层对象**：桥（`SoftwarePiPBridge.refreshController`，:320 起）按层身份绑定控制器，且活动中小窗（`isActive`）时拒绝重建控制器——换了新层，活动中的控制器仍绑着旧死层，当前小窗一样黑，还多一次控制器重建风险。软重建只重置同一层对象的内部状态（队列/时间基/格式），控制器绑定不动，是唯一能在活动小窗里当场起效的后路。换层只对下一次小窗会话有意义，那次会话本来就是全新 `start()`、全新层。

改动：`SoftwarePlayerView.swift` —— 状态变量 `failedFlushRebuildDone`/`pipLayerDead`（:1048/:1052）、`start()` 复位、重写 `recoverLayerIfFailed()`（:1194–1310）、新增 `rebuildRenderPipeline()`（:1312）。

### 日记验收

- flush 失败后应出现梯子行：「…flush 后 10 秒仍未恢复，重建渲染管线（新时间基＋格式描述重建）再次尝试恢复」，随后二选一：
  - 「软件内核小窗自有层已恢复渲染」（或「…已恢复渲染（停用后自行恢复）」）——恢复成功；
  - 「软件内核小窗自有层重建后 10 秒仍未恢复（状态持续 failed / …仍未恢复渲染（当前状态：…）），帧旁路已停用」——终局结论，之后不再有无结论的静默。
- 「flush 后未恢复渲染（当前状态：未知）」之后不再是死胡同：10 秒内必有重建行或恢复行或终局行其中之一。

---

## 3. 小修：作废/终局行误触失败上报（2.2.13 遗留）——文案 + 触发条件双改

### 根因：触发口径比「真正落失败页」宽

`Diary.swift:102` 旧触发条件：`entry.contains("播放失败：") || entry.contains("落失败页")`。而「落失败页」子串出现在三行**未呈现失败页**的日记里：

| 行 | 位置 | 为什么误触 |
|---|---|---|
| 「恢复链已达总时限 75 秒，停止重试落失败页」 | PlaybackEngine:5846（旧 :5760） | 在 `failNow` 之前写，后台链也走这里——#63 的 20:47:23.6/29.7 两次「日记自动上报：失败页触发，已排队」就是它触发的，实际未呈现失败页 |
| 「落失败页请求被拦：恢复链进行中，续等恢复链结论」 | PlaybackEngine:6486（旧 :6400） | 页被拦下、根本没落 |
| 「恢复链：播放页已退出且未在续播，整链作废，不落失败页」 | PlaybackEngine:6549（旧 :6463） | 整链作废、页已退出，没落 |

### 改动（两者都做）

1. **改文案**（三行去掉「落失败页」子串，语义不变）：
   - :5846 → 「恢复链已达总时限 75 秒，停止重试」
   - :6486 → 「失败页请求被拦：恢复链进行中，续等恢复链结论」
   - :6549 → 「恢复链：播放页已退出且未在续播，整链作废，不呈现失败页」
2. **改触发条件**（Diary.swift:102）：只认 `entry.contains("播放失败：")`，删掉 `|| entry.contains("落失败页")` 这一路；注释（:29–36、:95–100）同步改写，说明新口径的依据。

### 为什么真落失败页仍正常触发

「播放失败：」全仓唯一写入点是 `failNow` 终局的 `DiaryStore.shared.add("播放失败：\(text)")`（PlaybackEngine:6621），且它只在两条分流（后台链静默收口、播放页已退出作废）都返回之后才执行——即「播放失败：」出现 ⟺ 失败页真正呈现。PlayerView 的两处真落页行（:1738「播放页取址 20 秒硬超时，落失败页」、:1783「已 30 秒，强制落失败页」，文案保留）都直通 `failInitialLoad` → `failNow` → 「播放失败：」，上报不受影响；`failInitialLoad` 里恢复链进行中被拦的那一支本来就不落页、不应上报，新口径下也不报——这正是要修的行为。

### 日记验收

- 后台链终局失败、播放页已退出作废、失败页请求被拦时，**不再出现**「日记自动上报：失败页触发，已排队」。
- 真正落失败页时仍出现该行（且与「播放失败：」同窗）。

---

## 4. 启动闪退预防审计（小）——审计结论：启动路径已无可致闪退的强制解包点，本轮零改动

### 审计范围与方法

2.2.17 新装一打开就闪退（用户 2026-12-06 11:39 报），#62 显示 15:48 有 8 秒内连启 5 次，判别测试结果至今没回来。本轮扫了 App 启动路径上全部持久化状态解码：`LvguoNativeApp.swift` 构造顺序里的每一个 store 初始化、`AppData.readJSON/readJSONDictionary`、各 `fromJSON`/`parse`、feed 缓存、封面磁盘缓存、日记日志文件、legacy 迁移种子；并全仓 grep `try!`/`as!`/隐式解包/`fatalError`。

### 审计结果（逐项）

| 位置 | 结论 |
|---|---|
| `SettingsStore` init（Stores:195–260） | 防御式：`??` 默认、`as?` 转换、`JSON.dict*` 助手、`.bak` 回退 |
| `HistoryStore` init（Stores:531–540）+ `StationHistoryEntry.fromJSON`（:404–420） | 防御式：`as?` + `compactMap`，`guard !dramaId.isEmpty` |
| `DownloadJob.fromJSON`（Downloads:86–117） | 防御式，全字段 `??` 默认 |
| `AppearanceStore` / `ResourceSettingsStore` / `DownloadPreferencesStore` init（AppSettings:241–275 / :371–405 / :507–521） | 防御式：白名单枚举 + `??` 回退 |
| `DownloadManager` init（Downloads:174–256） | 防御式：书签解析失败回退并记日记，任务走 `fromJSON` |
| `ModuleStore` init/reload + `loadLibraryState`（ModuleStore:40–105 / :261–268） | 防御式：`try?` 全程，清单解析失败只记 `loadError` |
| `FileSourceStore` init（FileSources:190–215）+ `FileSource.fromJSON` / `FileProgress.fromJSON`（:110 / :150） | 防御式：`compactMap` + `JSON.dict*` |
| `LibraryStore` init（ScrapeLibrary:123–136）+ `ScrapedShow.fromJSON`（:89 起） | 防御式：`compactMap`，`id`/`sourceId` 为空整条丢弃 |
| `DanmakuPreferencesStore` init（Danmaku:40–80） | 防御式：clamp + 白名单回退 |
| `DiaryStore` init（Diary:46–60） | 防御式：`try?` 读文件 + `try?` 句柄 |
| `DiaryUploader.bootstrap`（DiaryUploader:300–317） | 异步、`try?`，不阻塞启动 |
| `LegacySettingsSeed`（AppSettings:140–168） | 防御式：`as?` + `.bak` 回退 |
| `FeedResolveCache`（StationFeed:447 起） | 纯内存，无磁盘加载 |
| 封面磁盘缓存（CoverLoader:136–138） | `try? Data(contentsOf:)`，失败返回 nil |
| `ModuleManifest.parse`（ModuleManifest:54–130） | `throw` 式解析，调用方全是 `try?`；无强制解包 |
| `JSON` 取值助手（ModuleModels:5–80） | 全部 `switch`/`as?`/`??`，无强制解包 |

全仓强制构造清点（均与持久化数据无关，不改）：

- `try!` 仅 3 处：`ModuleManifest.swift:50`（字面量正则 `^[a-z0-9][a-z0-9_-]{0,31}$`）、`FtpClient.swift:87/88/434/475`（字面量正则，FTP 路径、非启动路径）——字面量正则合法，不可能因坏数据触发。
- `as!` 仅 1 处：`SoftwarePlayerView.swift:1602`（`layer as! AVSampleBufferDisplayLayer`）——`SoftwarePiPSampleView` 的 `layerClass` 已覆写为该类型，UIKit 保证成立，非数据依赖。
- `fatalError()` 仅 1 处：`PlayerView.swift:428`（`required init?(coder:)` 标准桩，SwiftUI-only 应用不可达）。
- `Downloads.swift:1024` 的 `best!.bandwidth` 有 `best == nil ||` 短路保护。
- 无隐式解包可选类型声明。

### 结论与遗留判断

**启动路径上没有一条坏数据能走到的强制解包点，本轮第 4 项无代码改动。** 另有一点对闪退定性很关键：用户报的是「新装一打开就闪退」——新装时持久化文件根本不存在，各 store 全部走默认分支，坏数据连存在的前提都没有；所以 11:39 那次闪退更可能在启动路径的代码本身，而非持久化状态。判别测试（2.2.16 覆盖装）与 iOS 崩溃日志仍是定性它的决定性证据，本轮审计只是排除了「坏数据致闪」这一支。

### 日记验收

- 无新增验收行（本项无行为改动）。若日后仍有启动闪退，崩溃日志与覆盖装判别测试是唯二证据，不再从持久化解码方向查。

---

## 未动范围

- 单变体 403 阶梯等待（仍无日记证据）：未碰。
- 播放控件修复（EQ/字幕/音轨/画面比例）：另排，未碰。
- 推荐流退后台接小窗 C1：单独大轮，未碰。
- 选季：无新日记行，未碰。

## 复核备忘（供主代理两遍检查）

1. **自查已纠正的一处笔误**：写 `startSoftwareKernel` 的软解应用句时，第一版误把 `softwareRequest = routed` 写成 `= nil`，当即发现并改回（现为 :4289 的 `if chainForceSoftwareDecode` 块 + :4292 的 `softwareRequest = routed`）。grep 已确认赋值正确，请复核时再看一眼该处。
2. `KSOptions.hardwareDecode` 的可写性已用 KSPlayer 2.3.4 源码核实（`AVFFmpegExtension.swift` 的 `options?.hardwareDecode ?? false` 决定是否挂 VideoToolbox；README/DeepWiki 的 `public var hardwareDecode = KSOptions.hardwareDecode`），但本机无 Xcode，CI 是第一道真编译——若该属性在所锁版本不可写，CI 会在此处报错。
3. `escalateToSoftwareDecode` 复用 `logDecodeRebuildRearmed()`：兜底重开同样是新会话、看门狗同样重新武装，行文「解码重建衔接」与计数「2/2 次」均属实；兜底本身的说明由「解码停滞软解兜底」行承担，两行成对出现、语义不冲突。
4. 第 2 项 `pipLayerDead` 置位后 tick 静默放行：死层无新帧可入队，状态不会自行翻转是已知局限——终局结论行就是为此而设；下一次小窗会话（全新 `start()`、全新层）不受影响。
5. 第 3 项的 PlayerView 两处「落失败页」文案刻意保留：它们是真落页的前置行，且新触发条件不依赖该子串，保留可维持日记可读性。
