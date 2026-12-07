# 绿果 2.3.5：选季 S 标记 + 播放器控件修复 + 画质核查

- 版本：2.3.4/build 62 → 2.3.5/build 63
- 来源：用户 2026-12-07 22:55 连报三问题（选季行不显示、画质基本都差、控件几乎都没用）

## 1. 选季行不显示（根因：parse 不认 S1/S2）

`SeriesSeason.parse` 只认「第X季/第X部/Season N」，模块数据大量用 S1/S2（如《修仙五百年》S1/S2），系统性漏查。

- `Views/SeriesSeason.swift`：`parse` 增加模式三 S 标记（S 后 1–2 位数字，不区分大小写；S 前一位不是拉丁字母/数字，如 US1 不认；3 位以上不认；数字后须是结尾或非数字，S1E2 认作第 1 季）；`searchQuery` 同步增加同一模式分支，`headQuery` 基于 searchQuery 派生，无须另改。
- `Views/DramaDetailView.swift`（`lookupSeasons`）：解析成功但查询词为空（标题只剩标记本身）时新增日记「选季查找：解析为第 N 季但查询词为空，不查」；不足两季新增日记「选季不足两季（命中 N 季），不显示选季行」。日记现覆盖解析失败、查询失败、不足两季三种情况。
- 验证：本机无 Swift 工具链，Python 模拟 19 个标题全过（修仙五百年 S1/S2 互认、全球死考第七季、Season 3、第X季/第X部不回归；US1/S123/S0/裸数字/无标记全拒）。`ScrapeLibrary.swift:1314/1319` 也调 searchQuery/headQuery 做刮削换词重试，S 标题同向受益。
- 注意：S1E2 的 E2 留在系列名里，searchQuery 会带出「某某剧 E2」，全标题原样那路查询可兜底；若真机发现 E2 干扰搜索，再议是否连 E\d+ 一起剥。

## 1b. 选季直通模块 seasons()（模块侧 ⑤ 回复后追加）

约定见 `module-profile-spec.md` 末尾「选季约定」一节。模块提供 `seasons()`，每项保留完整 `drama` 并补扁平字段 id/dramaId/sourceId/title/cover/remark/totalEpisode。

- `Modules/ModuleProvider.swift`：新增 `fetchSeasons(sourceId:)`，调 `pool.call("seasons", [sourceId])`；先认模块 manifest 是否声明 `seasons` 能力，未声明返回 nil；信封 `{ok,data}`、`data.items` 或直接数组都认；`ok:false`/形状不对返回 nil；返回 null 视为空数组。空数组本身不是错误。
- `Views/SeriesSeason.swift`：新增 `seasonNumber(from:)`，只取季号（remark 这类只有标记本身的文本，`parse` 因 base 为空返回 nil；中文标记、S 标记、Season N 三种都认）。
- `Views/DramaDetailView.swift`（`lookupSeasons`）：先调 `seasons()`，扁平字段直建菜单（`buildSeasons`/`seasonEntry`：完整 drama 为底，扁平字段覆盖；季号/标签从 remark/title 解析；同季首条赢、与当前条目同 id 的可替换；当前季不在列表里时补当前条目兜底）；≥2 季即显示并 return。不可用/报错/返回空/可用不足两季时回退标题搜索（S1/S2 已认），回退后仍不足两季才不显示选季行。日记分三种：取回 N 项建菜单 N 季 / 取回 N 项可用 M 季回退 / 调用失败回退；空数组不记错误日记。
- 注意：模块只实现 `seasons()` 但不在 manifest capabilities 里声明时，宿主不会调它——模块须声明 `seasons` 能力。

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

## 4. 画质胶囊常显（用户追加，并入 2.3.5）

背景：清晰度菜单/胶囊只在变体数 > 1 时才显示；多数视频只有一个变体（模块不给 1080P 地址），控制栏上根本看不到画质调节，用户以为没有。

- `Player/PlayerView.swift` 两处门控同改：横屏工具栏清晰度 Menu（`activeRequest.variants.count > 1` → `!activeRequest.variants.isEmpty`）、设置面板「清晰度」Section（`qualityOptions.count > 1` → `!qualityOptions.isEmpty`）。单变体时显示当前画质（`qualityLabel` 已有单变体口径），点开菜单只列当前这一档并加一行「仅此一档」；多变体行为不变。未改选流逻辑，未动 `qualityDisplayOptions` 分组规则。无变体时仍不显示（空菜单无意义）。

## 检查

- 协调员复核：选季 parse/sMarkerSpan 全文读过（失败分支正确推进 searchFrom，无死循环）；控件新增标识逐个 grep 到定义；`pipPossibleNow`、`contentMode(for:)` 全仓零残留引用；损坏签名扫描干净（`guard!`、`)??`、`,!` 零命中；`[a-z0-9]!` 仅旧有 `video!`/`url!`/`as!` 各处，非本次新增）；七文件括号平衡。
- 选季直通第二遍复核：`lookupSeasons` 前置分支、`buildSeasons`/`seasonEntry`、`fetchSeasons`、`seasonNumber` 全文读过；新标识 `seasonNumber`/`fetchSeasons`/`buildSeasons`/`seasonEntry` 各仅 1 处定义、引用均有定义；旧门控 `variants.count > 1` / `qualityOptions.count > 1` 全仓仅剩注释提及。
- 各工人按 swift_pre_push_check 做静态扫；本机无 Xcode/swift、无真机，第一道真编译是 CI，需真机验收：选季行出现与切换（模块 seasons() 与搜索回退两路）、EQ 拖动即时变、字幕/音轨面板出现与切换、8 档比例逐档、锁屏 3 倍速显示、单变体画质常显与「仅此一档」。

## 改动文件

- `ios-native/LvguoNative/Views/SeriesSeason.swift`
- `ios-native/LvguoNative/Views/DramaDetailView.swift`
- `ios-native/LvguoNative/Modules/ModuleProvider.swift`
- `ios-native/LvguoNative/Player/PlayerView.swift`
- `ios-native/LvguoNative/Player/SoftwarePlayerView.swift`
- `ios-native/LvguoNative/Player/PlaybackEngine.swift`
- `ios-native/LvguoNative/Player/PlaybackActivityManager.swift`
- `ios-native/LvguoNative.xcodeproj/project.pbxproj`（2.3.5/build 63）
- 本报告

## CI 记录

- 第一推 commit `f85060d4`，run 47854775585：job 排队 15 分钟未获 macos-26 runner、零步骤即被取消（conclusion: cancelled），未编译，非代码问题；工作流 `concurrency.cancel-in-progress: false`，无新推送顶掉它；GitHub MCP 无 rerun 工具。补推重触发（SeriesSeason.swift 仅加注释行，无行为改动）。
- 补推 commit `d37d49c9`（重触发，SeriesSeason.swift 注释行 + 报告 CI 记录），run 47859924696：completed failure，Build (unsigned) 步失败，报错同下（SoftwarePlayerView.swift:2331:16，`if let engine` 绑非空形参）。
- 最终推 commit `77b38c1e`（选季直通 + 胶囊常显），run 47861500916：completed failure（16:10:13–16:16:23），Build (unsigned) 步失败，IPA 未出。报错原文（check-run annotations，job 146778205162）：`ios-native/LvguoNative/Player/SoftwarePlayerView.swift:2331:16: error: initializer for conditional binding must have Optional type, not 'PlaybackEngine'`。根因：控件工人 Q1 新增的 EQ 同步块写在 Coordinator.attach 内，`if let engine`，但 attach 的 `engine` 是非空形参（`engine: PlaybackEngine`，`self.engine = engine` 在前），不是 Coordinator 的弱可选 `engine`；其余 `if let engine` 均在无形参遮蔽的方法里、绑弱可选，无问题。注：匿名 API 下 job 日志被 403（须仓库管理员权限），报错取自 check-run annotations 端点（公开可读）；GitHub MCP 工具目录无取 workflow 日志的工具。
- 修复推（本次）：`SoftwarePlayerView.swift` attach 内 `if let engine { … }` 改为直接取形参（`let eq = engine.currentEQ`，四行赋值不变），另补一行注释说明不可再解包；其余文件不动。两遍复核：改后 attach 体内再无 `if let engine`（其余 5 处均在 attach 体外、绑弱可选）；损坏签名干净（`guard!`、`)??`、`,!` 零命中，`[a-z0-9]!` 仅旧有 1842 行 `as!`）；括号平衡。本次推送 commit 待填，run 待填。
