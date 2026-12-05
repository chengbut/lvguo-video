# 2.2.13 轮次报告（取材日记 #34–#39，用户 2026-12-05 17:04 点头开修）

版本 2.2.13（build 48）。本轮 6 类缺陷，改动 5 个代码文件 + 工程文件。逐缺陷根因与改动点见 `round-2.2.13-fix-report.md`，此处记结论与验收口径。

## 修复内容

1. **单变体死节点快速落页（#38/#39 两次失败页）**：403 零退避在单变体下 6 次尝试 12 秒烧完、75 秒预算没用上。`scheduleRecovery` 加「死路等待」：轮换耗尽且重取址没拿到新路线且属 403/回环类时，重装前按剩余预算/剩余次数摊 3–15 秒等待节点恢复；75 秒总时限与 6 次上限未动，落页仍由 handleFailure 收口。手动重试经核对已走新鲜取址，未动。
2. **退页后链不停、后台落失败页（#36）**：正常 shutdown 路径完好，该次退页未走到关停。修落页一头：新增 `playerPageAttached` 标记（onAppear 置真 / onDisappear 置假），`failNow` 前置守卫——页面已退出且不在小窗续播且不在播放中时整链作废、不落失败页。《后台播放标准》正当路径（退后台不走 onDisappear、小窗/后台音频续播时守卫绕过）不动。
3. **健康播放误报加载超时（#35 两次、#36 一次）**：30 秒兜底由每次 startSoftwareKernel 武装，同代次重开后 phase 恒停 .loading 而帧与进度都在走。开火前先核对真实状态：有首帧证据、或位置越过起点且 35 秒内有进度推进的，撤销超时并按首帧口径对齐 phase；真卡死由 ready 后停滞看门狗接管。30 秒数值未动。
4. **解码停滞误判网络 + 硬解会话失效簇（#35/#36）**：FFmpeg 日志桥新增锁保护的硬解错误计数（三类签名折叠前计数、随会话清零）；停滞定性加数据面判据（缓冲领先 ≥10 秒 / 已缓冲至片尾 / 硬解错误 ≥20 → 解码停滞），统一入口 `handleSoftwareStall`：解码停滞时同计划同位置重开软件内核重建解码会话（每链 ≤2 次，不换节点不重取址），仍不恢复才回既有链收口。playbackEnded 守卫保留。
5. **首页刷新 CancellationError 记失败（累计 4 次）**：HomeView 三处刷新 catch 加取消口径（CancellationError / Task.isCancelled / URLError.cancelled），命中只记取消行、不清内容不置 errorText。
6. **小修两件**：(a) 日记令牌钥匙串可访问级别改 AfterFirstUnlock（writeToken 设属性 + readToken 时 SecItemUpdate 迁移存量），读不到令牌的跳过行附钥匙串状态码，-25300 与 -25308 可分；(b) 小窗层 flush 恢复补结果行（10 秒仍 failed 记一行、离开 failed 未回到渲染记一行），行为未动。

## 裁决点

- 缺陷 1 的等待摊分常量（3–15 秒）为主聊天接受：不突破用户已确认的 75 秒/6 次数值，代价是单变体死节点时失败页最晚约 75 秒才出现，换取节点在预算内自愈的机会（#25 实证同地址约 105 秒后可回 206；预算外仍落页）。

## 两遍检查（主聊天）

- 第一遍逐行：死路等待块（含睡后 !Task.isCancelled 复核）、failNow 守卫、加载兜底真实状态核对、handleSoftwareStall 与两处调用点、日志桥计数（log() 锁内）、HomeView 三处 catch、DiaryUploader 三处、PlayerView onAppear/onDisappear 配对——逐处读实。
- 第二遍全量：chainReResolveQualifies 抽取口径与原内联逐字一致；noteSoftwareReady/kernelHasRenderedFrame/chainActiveElapsed/startPosition(var) 等引用符号全部 grep 到定义；计数器（chainSameAddressWaits/decodeRebuildsThisChain）在 load() 链重置块清零；损坏扫描五文件干净；版本号 2.2.13×4 / build 48×4 已核。

## 真机验收点

1. 单集撞 403 时不再十几秒落失败页：日记出现「同地址等待节点恢复」行，预算内节点恢复能直接播起。
2. loading 阶段退页后不再凭空落失败页：日记出现「播放页已退出且未在续播，整链作废」行。
3. 播到尾/正常播放不再误报「加载超时（30 秒没有开始播放）」：出现的是「30 秒超时撤销（装载实际已起播）」行。
4. 缓冲满画面冻住时定性走「解码停滞」并重建解码会话，不再换节点空转。
5. 首页刷新不再出现 CancellationError 失败行（改为「刷新被取消」行或无行）。
