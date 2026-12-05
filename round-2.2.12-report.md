# 2.2.12（build 47）轮次报告

取材：2.2.11 真机日记 issue #33（02:02–02:11，《修仙五百年》第 91–99 集）。

## 问题一：播完反判失败，落失败页（三处叠加）

1. **停滞检测在已播完的流上开火**：播完后 phase 仍 .ready、intentToPlay 不变、无任何「已结束」状态，冻结位置与真卡死在判定条件上完全相同。02:11:51.6 正是看门狗 5 秒刻度开的火（末次进度 02:11:36.6，15.0 秒触发，分秒不差）。
2. **75 秒预算被健康播放耗尽**：chainStartedAt 只在 load 与一次性首次成功时重置；第 99 集 66 秒健康播放把预算吃光，开火时链龄 ≈80 秒 >75，handleFailure 直接 failNow 零重试。预算本意是「失败/恢复耗时上限」，起算点错了，数值没错。
3. **第 99 集是最后一集**：canNext 为假时无影子预开、无取址；播完 onNext 回空只弹不写日记的 toast「下一集加载失败」，页面停在已播完的流上，15 秒后被停滞检测判死。

## 改动

1. **播完标记 `playbackEnded`**：两处真播完入口置位（noteSoftwareEnded、AVPlayerItemDidPlayToEndTime，提前结束分支不变）；load()/seek() 清零（play() 不清，片尾点播放不移位置）；三处停滞判定各加 `!playbackEnded`；重复结束回调去重。
2. **链时钟随健康播放续命**：两处位置推进块（软件/系统）里 phase == .ready 时 chainStartedAt = Date() 并清挂起累计；75 秒预算从此只计「自末次健康进度起的失败/恢复耗时」；恢复预算（次数）不随进度清零；75 秒数值、6 次上限、全部预算检查点不动。
3. **末集提示**：switchEpisode 见 canNext/canPrevious 为假直接弹「已经是最后一集」/「已经是第一集」，不走取址；取址失败仍走旧路。推荐流 advanceEpisode 未动（无 toast 通道；播完标记已堵住失败页）。
4. **创建留痕**：PlayerPage.init 的日记行删除；改 .onAppear 一次性标志内记「播放页已创建：《当前集标题》」再调 start()——标题取当前集。白屏二分定位仍成立。

新口径下 #33 推演：第 99 集播完 → playbackEnded → toast「已经是最后一集」，无取址无重装；三处停滞判定全被挡住，02:11:51.6 无失败、无失败页；若真有第 100 集且取址失败，走「下一集加载失败」toast + 同样不落失败页；若中途真卡死，链龄从末次进度起算，恢复链有完整 75 秒 + 6 次预算。

## 问题二：播放页日志每 5 秒刷一条、标题恒错（日志误记，非真重建）

唯一落点在 PlayerPage.init，SwiftUI 父视图每次重算 body 都会重建结构体重跑 init。驱动链：引擎每 5 秒 onProgress → session.onProgress → historyStore.record → @Published entries 发布 → 详情页 @EnvironmentObject 重算 body → .fullScreenCover 闭包重跑 → init 重跑。标题 ·49 是打开时那一集的请求标题，之后连播只更新 currentRequest。非真重建的反证：真重建会重建 @StateObject engine、播放每 5 秒重开，实际全窗播放连续。

两遍检查：实现线六类自查全过（无新系统 API；新符号 grep 回定义；括号平衡全 0；损坏签名无命中）见 round-2.2.12-fix-report.md；主控复核播完标记四处、链时钟续命三处、末集 toast、onAppear 一次性留痕逐段读代码通过。

## 待真机验收

- 播完最后一集：提示「已经是最后一集」，不再落失败页；
- 长集（>75 秒）中途真卡死：恢复链仍有完整预算重试；
- 「播放页已创建」每集只记一次，标题与当前集一致。
