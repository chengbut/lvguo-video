# 2.2.19 修复报告：启动闪退（推荐流缓存字典竞态）

只修代码，未推送、未打包、未改版本号。

## 结论

根因：推荐流的两个预取缓存是普通类、无任何隔离/锁，其 `async` 方法在启动时被多路并发任务同时读写字典，与主线程的同步读交错，Swift 字典在 rehash 中途被读到损坏表项 → 主线程 `EXC_BAD_ACCESS`。修法：两个类标 `@MainActor`，全部字典访问串行到主线程，竞态按构造消除。

## 竞态到底是什么

崩溃证据（已定性，直接用）：`LvguoNative-2026-12-07-112708.ips`，2.2.18 build 53，启动后 0.34 秒主线程崩，`KERN_INVALID_ADDRESS at 0x8000000000000010`；崩点是 Swift 字典原生哈希表查找（桶步长 112，第二次解引用第一次查出的值——表里已是损坏指针）；崩溃瞬间另有 6+ 线程在同一查找代码区。用户连点 10 次前 9 次闪退、第 10 次打开，同日 11:13 曾正常冷启动——间歇性竞态。

### 涉事字典（均在 `ios-native/LvguoNative/Views/StationFeed.swift`）

| 字典 | 位置 | 说明 |
| --- | --- | --- |
| `FeedDetailCache.storage` `[String: (drama, chapters)]` | 约 355 行 | 详情缓存 |
| `FeedDetailCache.inFlight` `[String: Task<...>]` | 约 357 行 | 在途 detail 合并 |
| `FeedResolveCache.storage` `[String: Entry]` | 约 475 行 | 地址解析缓存 |
| `FeedResolveCache.inFlight` `[String: Task<...>]` | 约 476 行 | 在途 resolve 合并 |
| `FeedResolveCache.failureStreaks` | 约 490 行 | 预取失败退避计数 |

### 为什么会并发（关键语义）

项目是 Swift 5.0 语言模式（`SWIFT_VERSION = 5.0`），编译器不诊断此类数据竞争。`FeedDetailCache.detail()` / `FeedResolveCache.resolve()` / `awaitInFlight()` 是**非隔离 async 方法**：`@MainActor` 调用方 `await` 它们时，方法体跳到**全局并发池**执行，不继承主线程。

启动 0.34 秒内同时发生的访问：

- **主线程**：`StationFeedView.onAppear`（约 1426 行）→ `detailCache.prefetch` / `resolveCache.prefetch`；`syncShadowBoxes`（约 1700 行）→ +1/+2 条 `box.startPreheat()` → `loadShadowFromCaches`（`@MainActor`，约 922 行）→ `detailCache.peek()` 同步读；`FeedCellView.onAppear` → `activateIfNeeded` → `attemptActivation`（`@MainActor`，约 773 行）→ `resolveCache.take()` 同步读。
- **全局并发池**：`detail()` 体在池线程读写 `storage`/`inFlight`，其内层 `Task {}`（池线程）回写 `storage`；`resolve()` 体在池线程调用 `detail()`；`awaitInFlight()` 体在池线程读 `inFlight`；`prefetch()` 的任务体（继承主线程）写 `storage`/`inFlight`。

即：主线程同步读 × 池线程多路写，同一张无锁 Swift 字典——与崩溃特征（主线程查表读到坏指针、多线程同在查找代码区）逐一吻合。时序上，0.34 秒时引擎恢复链尚未跑（失败要数秒后），链状态不可能是崩点。

### 已查清无竞态（不用再查）

`ModuleSharedState`（`ModuleRunner.swift:29`，全持锁）、`CoverImageCache.inFlight`（NSLock）、`PlaybackResourceLoader`（NSLock）、`AppSettings.perSource`（NSLock）、`PlaybackEngine.variantVerdictCache`（NSLock）、`LocalFileServer` 各注册表（`proxyLock`/`headWarmLock`/`fullWarmLock`）、`DownloadManager` 字典（均持锁）、`ModuleRuntimePool`（持锁）、`DiaryStore.entries`（非主线程 dispatch 回主线程）。`FeedShadowRegistry.boxes` 与 `FeedSeenStore.cachedIDs` 只有同步方法、调用方全是主线程视图代码，无池线程介入，安全。

## 改了什么（仅 1 个文件，2 处）

文件：`ios-native/LvguoNative/Views/StationFeed.swift`

1. **约 351 行**：`final class FeedDetailCache` 前加 `@MainActor`（附注释说明隔离口径与根因）。
2. **约 471 行**：`final class FeedResolveCache` 前加 `@MainActor`（同上）。

其余代码零改动：不加新功能、不改行为、不碰 `module-config/`、不改版本号。

## 为什么能消除竞态（不是缩小窗口）

- `@MainActor` 后，两个类的全部方法（同步与 async）都在主线程串行执行：`storage` / `inFlight` / `failureStreaks` 的一切读写同一时刻只可能有一方在跑，字典永远不会被并发 rehash/读到半写表项。
- 类内 `Task {}`（`detail()` 的内层任务、`prefetch()` 的任务体）由 `@MainActor` 方法创建，继承主线程，写回仍在主线程；`resolve()` 内调 `detail()` 是同 actor 调用，无跨线程。
- 主线程不被阻塞：`detail()`/`resolve()` 内 `await` 模块网络调用（1–3 秒）时只是挂起，主线程让给别的工作；`await task.value` 等待同 actor 任务也不死锁（挂起不占线程）。
- 调用点已逐个核对，全部是 MainActor：`attemptActivation`（`@MainActor`，约 773 行）、`loadShadowFromCaches`（`@MainActor`，约 922 行）、`StationFeedView.onAppear` / `prefetchNextAndMaybeLoadMore` / `widenPool`（主线程视图代码）、`resolve()` 内部（同类方法）。无任何非 MainActor 调用方，编译无隔离冲突。两个类只在 `StationFeedView` 的 `@State`（约 1342–1343 行）构造，`FeedShadowContext` 只存引用不跨线程调用。

## 推送前自查（按 `swift_pre_push_check` 技能）

- 仅加 2 行注解 + 注释，无新增复杂表达式（无类型检查超时风险）。
- 无 get-only 属性原地赋值、无 ViewBuilder 闭包内裸赋值、无 `nonmutating set`、无 `[weak self]` 新增、无首次使用的系统/C API、无关联值枚举 `==`。
- 改动区已 grep 损坏签名（`guard!`、`)??`、`[a-z0-9]!`、`,!`），干净。
- 父代理推送前仍须全量核对（本机无 Xcode，不能真编译）。

## 真机验收

1. **反复冷启动**：杀后台后冷启动 2.2.19，连续 10 次以上不再闪退（2.2.18 是连点 10 次前 9 次闪退）。重点看启动后 1 秒内——旧崩点在 0.34 秒。
2. **首帧正常**：推荐流首条正常出画、+1/+2 切换跟手（预热链路未变，只是串行化）。
3. **日记**：看启动后「推荐流预热」「推荐流扩池重排」「首帧就绪」等行正常出现；不应再出现启动闪退对应的崩溃日志（`LvguoNative-*.ips` 不再新增启动后 0.3 秒左右的 `EXC_BAD_ACCESS`）。
4. 若仍闪退：新崩溃日志的崩点偏移若不在字典查找区（0x2c406c 附近），说明另有竞态，按新日志重新定案。

## 未修 / 留待观察

- `PlaybackEngine` 的恢复链字典（`chainFailedVariantURLsByHost` 等，`PlaybackEngine.swift` 约 2029–2075 行）：非 `@MainActor` 类内状态，播放中失败恢复路径读写。启动 0.34 秒时跑不到那里，与本次崩溃无关；是否需要同样隔离，另轮评估，不在本轮动。
- `FeedShadowRegistry` / `FeedSeenStore`：同步方法、调用方全主线程，无竞态，未动。
- 2.2.18 其余验收状态不变：解码类定性锁定已验证；软解兜底装上新版后尚未出现同类停滞，无新证据；日记水位 #66。
