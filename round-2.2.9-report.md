# 2.2.9（build 44）轮次报告

取材：2.2.8 真机日记 issue #8 A 段（20:55 冷启动段）。

## 修复：僵尸看门狗自持循环（推荐流预热装载释放后）

真机三连（20:55:10.9 / 19.9 / 29.6）：预热条目《主妇的底牌》被滑过释放后，其首帧看门狗未取消，满 8 秒开火进恢复链；恢复链「无剩余变体→重装同一计划」又武装新看门狗，8 秒一轮自持，每轮真发网络请求，第三轮发生在用户退出播放页之后。

根因：`StationFeed.releaseShadow`（全部影子/预热释放的唯一汇点）对引擎只做 `pause()`——装载仍是引擎当前代次、phase 停在 `.loading`，2.2.8 的代次门与阶段守卫都拦不住；全仓看门狗取消点只有 load/shutdown/failNow/证据到达/arm，释放路径一处不沾。

改动（PlaybackEngine.swift、StationFeed.swift）：
1. 引擎新增 `loadRetired` 标记 + `retireCurrentLoad(reason:)`：置标记、当场取消看门狗/恢复/重试任务、复位恢复中标记、落日记；`load()` 复位标记。
2. `releaseShadow` 在 `pause()` 后调 `retireCurrentLoad`——滑过/离场/打开失败/内存警告四条释放入口一处接线全覆盖。
3. 三道兜底：看门狗 tick 每拍先查标记（落「首帧看门狗随装载释放作废」收手）；`handleFailure` 入口认标记整链终止；`scheduleRecovery` 取址回来、真正 `load()` 前再查一次（覆盖 retire 时任务已在 await 取址的窗口）。
4. 首帧证据对齐：软件内核证据置位唯一通道是 KSPlayer 状态委托回调——已暂停/脱离窗口的装载帧真渲染了也可能再无状态跃迁送达（真机 12.2 采样层帧在流、证据恒假）。看门狗 tick 现每拍以 `kernelHasRenderedFrame()`（与影子证据同一口径，O(1) 查 pixelBuffer）对齐，命中即按证据到达处理。新 KSPlayerLayer 每次打开新建、pixelBuffer 初始为空，无误置风险。

未动：当前代次真卡死 8 秒进恢复链、75 秒预算、变体轮换、代理存活延期、解码风暴早退 waited≥4s 下限，全部保留。热路径每拍只多一次布尔读 + 一次可选链调用。

两遍检查：实现线自查（终止方式→看门狗作废 10 行对照表、六类全过、损坏签名干净）见 round-2.2.9-fix-report.md；主控复核关键点位（retireCurrentLoad 本体、load 复位、tick 守卫、handleFailure 入口、scheduleRecovery 重装前守卫、releaseShadow 接线）逐段读代码通过。

## 待真机验收

- 推荐流快速滑过多条后，日记不应再出现与已滑过条目有关的「起播首帧超时 8 秒」与无谓重装；
- 日记应能看到「装载已随释放作废」行（释放时）；
- 正常卡死集的恢复链行为不变（该换变体仍换）。
