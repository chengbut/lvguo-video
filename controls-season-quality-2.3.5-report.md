# 绿果 2.3.5：选季 S 标记 + 播放器控件修复 + 画质核查

- 版本：2.3.4/build 62 → 2.3.5/build 63
- 来源：用户 2026-12-07 22:55 连报三问题（选季行不显示、画质基本都差、控件几乎都没用）

## 1. 选季行不显示（根因：parse 不认 S1/S2）

`SeriesSeason.parse` 只认「第X季/第X部/Season N」，模块数据大量用 S1/S2（如《修仙五百年》S1/S2），系统性漏查。

- `Views/SeriesSeason.swift`：`parse` 增加模式三 S 标记（S 后 1–2 位数字，不区分大小写；S 前一位不是拉丁字母/数字，如 US1 不认；3 位以上不认；数字后须是结尾或非数字，S1E2 认作第 1 季）；`searchQuery` 同步增加同一模式分支，`headQuery` 基于 searchQuery 派生，无须另改。
- `Views/DramaDetailView.swift`（`lookupSeasons`）：解析成功但查询词为空（标题只剩标记本身）时新增日记「选季查找：解析为第 N 季但查询词为空，不查」；不足两季新增日记「选季不足两季（命中 N 季），不显示选季行」。日记现覆盖解析失败、查询失败、不足两季三种情况。
- 验证：本机无 Swift 工具链，Python 模拟 19 个标题全过（修仙五百年 S1/S2 互认、全球死考第七季、Season 3、第X季/第X部不回归；US1/S123/S0/裸数字/无标记全拒）。`ScrapeLibrary.swift:1314/1319` 也调 searchQuery/headQuery 做刮削换词重试，S 标题同向受益。
- 注意：S1E2 的 E2 留在系列名里，searchQuery 会带出「某某剧 E2」，全标题原样那路查询可兜底；若真机发现 E2 干扰搜索，再议是否连 E\d+ 一起剥。

## 2. 画质差（宿主侧无问题，模块侧缺地址）

核查结论：宿主侧没问题，未改任何文件。

- `mergeOfficialTiers`（ModuleModels.swift:445–483）：准入条件 `quality > 0 && hasAddress && !knownQualities` 正确；地址识别六键 + playlist/m3u8 文本；并入前归一化、后再过 `isPlayable` 复核。
- 选流（`parse` :515–529）：先在带 URL 的变体里取画质最大者，其次带播放列表文本者；官方 1080P 一旦带地址进来立即成为当前变体。
- 清晰度菜单（PlayerView `qualityDisplayOptions` :4168–4205）：对 variants 全量降序、同画质标线路 N；两处 `requestFromPlan` 都先滤可播；有 1080P 地址时一定进菜单、可被选中。
- 恢复链换变体按画质降序取剩余最高者；540P/480P 出现只因它们就是当前可播变体，不是宿主截档。
- 边界（非 bug）：选流 URL 优先于 playlist 文本（刻意对齐旧逻辑）；`plan.qualities` 为死字段，无消费处。

模块侧需求（一句话）：官方档位须带可播地址（url 或 playlist/m3u8 文本），尤其是 1080P，否则宿主只能播变体里最高的 720P。

## 3. 播放器控件（53 项复核，修 Q1–Q6）

复核：行号已漂移，按实际代码逐项复核，结论与 12-06 审计一致——46 双边生效、2 部分生效（画面比例×2 入口）、5 仅系统生效（EQ×3、字幕、音轨）、0 纯摆设；Q1–Q6 全部仍坏，无清单外新失灵。

- Q1 EQ 假滑杆：协议加 `kernelSetVideoEQ`；协调器写 `layer.options.videoFilters = ["eq=brightness=…:contrast=…:saturation=…"]`，口径复用 /200、1+/100；KSPlayer 源码核实滤镜每帧拿同一份 options，串变即地重建、不重开流。滤镜只在软解帧生效，开流前 `applyEQToOptions` 在 EQ 非零时关硬解并挂串；live 拖动只替换串里 eq= 项。
- Q2/Q3 字幕/音轨切换：协议加 `kernelSelectTrack`；协调器在 `reportTrackInfoIfNeeded` 同点把 `player.tracks` 回填引擎 `noteSoftwareTracks`，id 带 `ks-` 前缀；`selectSubtitle/selectAudioTrack` 按 activeKernel 分发到 `player.select(track:)`。另核实：裸 KSPlayerLayer 无字幕渲染，须补最小浮层——进度回调轮询当前启用轨 `search(for:)`，容器内贴 UILabel + UIImageView（锚画面底部、只现其一、不吃手势）。
- Q4 画面比例 8 档仅 3 档：删 `contentMode(for:)`；容器改 frame 托管，`layoutSubviews` 按系统侧 `PlayerContainerView.frame` 同一公式算帧，视图 `contentMode = .scaleToFill`；`videoRect` 软件分支改同一公式，弹幕锚点跟画面走。
- Q5 小窗按钮透明度说谎：删两处 `.opacity(pipPossibleNow ? 1 : 0.45)`，按钮常亮；`pipPossibleNow` 及面板 `pipPossible` 参数一并删除（已无引用）；成败反馈仍由双桥 `onFailed` 接 toast。
- Q6 锁屏速率写死 1.0：改为 `isPlaying ? Double(engine?.playbackRate ?? 1.0) : 0.0`。

边界（需真机验收）：EQ 中途拖动（已开流硬解流上从 0 拖到非零）要到下次开流才生效，未中途重开流（有意取舍）；图片字幕（PGS/DVDSub）解码能否自行启动未经核实，文本字幕是已核实路径。

## 检查

- 协调员复核：选季 parse/sMarkerSpan 全文读过（失败分支正确推进 searchFrom，无死循环）；控件新增标识逐个 grep 到定义；`pipPossibleNow`、`contentMode(for:)` 全仓零残留引用；损坏签名扫描干净（`guard!`、`)??`、`,!` 零命中；`[a-z0-9]!` 仅旧有 `video!`/`url!`/`as!` 各处，非本次新增）；六文件括号平衡。
- 各工人按 swift_pre_push_check 做静态扫；本机无 Xcode/swift、无真机，第一道真编译是 CI，需真机验收：选季行出现与切换、EQ 拖动即时变、字幕/音轨面板出现与切换、8 档比例逐档、锁屏 3 倍速显示。

## CI 记录

- 第一推 commit `f85060d4`，run 47854775585：job 排队 15 分钟未获 macos-26 runner、零步骤即被取消（conclusion: cancelled），未编译，非代码问题；工作流 `concurrency.cancel-in-progress: false`，无新推送顶掉它；GitHub MCP 无 rerun 工具。补推重触发（SeriesSeason.swift 仅加注释行，无行为改动）。
- 补推 commit 待填，run 待填。

- `ios-native/LvguoNative/Views/SeriesSeason.swift`
- `ios-native/LvguoNative/Views/DramaDetailView.swift`
- `ios-native/LvguoNative/Player/PlayerView.swift`
- `ios-native/LvguoNative/Player/SoftwarePlayerView.swift`
- `ios-native/LvguoNative/Player/PlaybackEngine.swift`
- `ios-native/LvguoNative/Player/PlaybackActivityManager.swift`
- `ios-native/LvguoNative.xcodeproj/project.pbxproj`（2.3.5/build 63）
- 本报告
