# 绿果视频 · 原生重写（native-rewrite 分支）

SwiftUI + AVFoundation + JavaScriptCore 的全量原生重写，与 Flutter 版同包名
`com.lvguo.video`，以便将来同签名覆盖安装、不丢数据。部署目标 iOS 26，
UI 使用系统原生液态玻璃（TabView 玻璃底栏 + glassEffect）。

总原则（用户 2026-11-27 定）：先照搬、再改——功能、条目、布局结构、
行为与 Flutter 版对齐是硬要求；控件外观用 SwiftUI/UIKit 系统控件即可，
不逐像素复刻 Flutter 自绘样式（用户 2026-11-27 补充尺度）。

## 工程结构

- `LvguoNative.xcodeproj`：文件系统同步组工程，源码在 `LvguoNative/` 下自动纳入。
- 5 页 TabView：首页 / 历史 / 资源 / 下载 / 我的。
- 播放器：`Player/PlaybackEngine.swift`（AVPlayer + 资源代理 + 恢复预算）
  + `Player/PlayerView.swift`（AVPlayerLayer 单一控件层 + 自绘控件 +
  AVPictureInPictureController 系统画中画）。
- 模块系统：`Modules/`，协议与 Flutter 版 Go 核心（native/core）完全一致，
  现有 JS 模块可原样运行。

## 修复轮 3（2026-11-27）：取流 TLS 失败诊断 + 页面布局结构修正

### TLS 差异表（Go 核心 vs 原生 URLSession）

| 维度 | Go 核心（Flutter 版，取流正常） | 原生 URLSession（修复轮 3 前） |
|---|---|---|
| 传输栈 | crypto/tls（模块 fetch 走 d.client；direct 时走 directClient） | CFNetwork（系统 TLS），`URLSession(.default)` |
| TLS 版本 | MinVersion TLS 1.2，最高 1.3 | 系统默认（1.0–1.3 协商） |
| ALPN | http.Transport 恒带 NextProtos（h2、http/1.1） | 系统决定，应用层不可见、不可控 |
| 证书校验 | 标准校验（InsecureSkipVerify 仅当配置 InsecureTLS） | 标准校验 |
| 浏览器指纹通道 | 清单声明 `browserFingerprint: true` 的模块，其 baseURL 主机（+aliases）的 GET/HEAD 走 uTLS Chrome 150 指纹客户端（bogdanfinn/tls-client，随机扩展序、禁 HTTP/3、自带 cookie jar） | 无（清单未解析该字段，iOS 无公开 TLS 指纹控制 API） |
| DNS 兜底 | CDN 保护主机的 GET/HEAD 失败时经 DoH（alidns/google）换地址钉连重试（cdnTransport） | 系统解析，无兜底 |
| 代理 | proxyRouter（系统/手动） | 系统代理（.default 配置） |
| 超时/重试 | 客户端 45s；fetchText 多候选轮换、模块层整链重试 | 单次尝试，失败即回 |
| 请求头 | 模块头逐字 Set（Go 仅代管 Host/Content-Length/Connection） | setValue 设置；Host/Content-Length/Connection 同样由 CFNetwork 代管（等价） |
| Cookie | 主客户端无 jar（浏览器通道有） | .default 共享 cookie 存储 |

### 诊断结论（握手级探测，未调用任何业务接口）

对模块取流端点（api5-normal-sinfonlineb.fqnovel.com、reading.snssdk.com，
经本机出口 CONNECT 隧道做纯 TLS 握手探测，www.apple.com 作对照）：

1. **不带 ALPN 的 ClientHello 被网关黑洞**：两端点均握手无响应直至
   超时；对照组 apple.com 无 ALPN 正常完成。带 ALPN（h2/http/1.1
   任意）时两端点 TLS 1.2/1.3 均可握手，服务端恒选 http/1.1，
   重复 8 次全成功。
2. **真机失败是间歇性的**：同一截图里「播放器接口」分支的设备注册
   已通过 TLS（失败在「未返回设备号」的业务层），而签名/App 分支
   报 -1200——不是全量封杀，更像 DSA CDN 边缘节点对协商形态的
   容忍度不一致（该域名 CNAME 链进 `*.c.dsa.cdnbuild.net` 的
   L7 调度，逐次解析落点不同）。
3. Go 在同机同网正常的原因：ALPN 恒开、模块层整链重试、CDN 通道
   的 DoH 换址重试——单次握手落到坏节点也会被后续重试绕开；
   原生旧实现单次尝试、无任何连接级重试，一次落空即整链失败。

### 本轮修复（只动 host 传输层，通用机制，无模块特判）

- `ModuleHostBridge.perform` 改为**传输变体阶梯**：标准配置 →
  全新临时会话（新连接/新 DNS 选择/不复用连接池）→ 临时会话 +
  TLS 最高 1.2；只对「请求字节未送达服务端」的失败换变体重试
  （握手失败 -1200、连不上 -1004、DNS -1003/-1006 恒重试；
  超时 -1001、连接丢失 -1005 只重试 GET/HEAD），总时长仍受
  原 timeout + 10 秒约束；成功变体按主机记住（provider 级共享），
  后续请求直达。fetch/fetchText/fetchPlaylist/prepareWebMedia
  共用此入口，一处修复全链生效。
- 失败文案带上 NSURLError 错误码（如「A TLS error caused the
  secure connection to fail.（-1200）」），下一轮真机截图可直接
  定位失败类别；诊断日志只记主机名与错误码，不记 URL/参数。
- 若真机复测仍全线 -1200，则证据指向服务端按 TLS 指纹拦截
  CFNetwork——iOS 不暴露 ClientHello 定制 API，host 层无解，
  届时需另行评估内置第三方 TLS 栈（不在本轮范围）。

### 布局修正（逐项）

- 详情页：加 `.toolbar(.hidden, for: .tabBar)` 全屏 push，
  消除底部胶囊与 tab bar 双层叠加（Flutter 详情在壳外全屏）；
  错误卡改可折叠（默认首个失败原因，展开看全文，原文不删）。
- 播放页 chrome 按真实安全区落位（旧版整层 ignoresSafeArea +
  顶 10pt/底 10pt 写死边距，顶栏撞灵动岛、底栏压 Home 指示条）：
  顶栏 top = 安全区顶、间距 12→8 对齐 Flutter header；渐变罩
  改全出血独立层（竖屏 130/220、横屏 110/150，对齐两页 _Shade）。
- 竖屏底部按 Flutter 竖屏页重构：玻璃控制块（圆角 20，控制行
  只留上下集/播放/时间/倍速/选集 + 进度行）+ 独立集数条
  （选集入口带当前集、定时停止、小窗）；旧版十控件挤一行消除。
  清晰度/画面比例仍在设置面板，功能无删减。
- 暂停标记：竖屏改屏幕中央 72pt 圆钮（Flutter 竖屏页），
  横屏保留右下 68pt（右 20/底 92）。
- 锁定态锁钮：竖屏改右上角（安全区顶 + 6、右 12，对齐
  PlayerLockOverlay 竖屏 alignments），旧版落在屏幕正中；
  横屏保持左侧居中。
- 提示徽章：倍速徽章 top 改安全区顶 + 76（Flutter 竖屏页），
  toast 悬于底部控件块上方（安全区底 + 132）。
- 液态玻璃补齐（用户 2026-11-27 追加：能用原生液态玻璃的
  地方要用）：暂停钮（竖屏中央/横屏右下）改 glassEffect 玻璃
  圆钮、竖屏集数条改玻璃胶囊、播放设置/选集 sheet 背景改
  原生玻璃材质（presentationBackground + List 底色让出）；
  顶栏/锁钮原本就是系统玻璃钮，详情页头部/胶囊/错误卡/选集
  原本就是 glassEffect，未动。功能与布局对位不变。

## 修复轮 4（2026-11-27）：播放器「Cannot Open」深挖

真机证据（原生 1.3 build 2）：取流已通、能进播放器，但
AVPlayer 打开失败，播放页与日记都只有一句「原始错误：
Cannot Open」，没有任何底层信息。本轮先补诊断、再逐项排查。

### 诊断加深（任务一）

播放调试日记新增：播放计划摘要（类型 直链/播放列表文本、
主机名、变体数、文本计划的含加密 KEY 与否、凭据头名字——
不记任何头的值与地址明细）；资源代理每个子请求的路径
类型与返回状态（播放列表改写摘要含子地址构成/密钥/初始化
段/媒体组/变体/含加密 KEY/分片容器，分片成功只记首个与
每 25 个防刷屏，失败逐个记）；播放失败时 NSError 的
domain/code/userInfo 全量（地址脱敏为「类型@主机」）、
errorLog 最近 8 条事件（URI 类型、服务器地址、HTTP 状态、
错误域/码、注释）、accessLog 末条。日记页与播放失败页
显示应用版本号（AppVersion，本轮起 build 3）。

### 逐项排查结论（任务二）

- (a) **内容信息 contentType 是真嫌疑（已修）**：整表与
  文本两条播放列表路径此前写死 `contentType = "public.m3u8"`，
  该标识不是系统注册的 UTI（注册值是 com.apple.mpegurl，
  即 UTType(filenameExtension:"m3u8")）。AVPlayer 靠
  contentInformationRequest 的类型认定资产形态，未注册
  类型可直接导致资产无法打开。已改为动态取注册 UTI。
  流式路径的内容长度改为如实填报：206 时不再把分段长度
  当全长（只认 Content-Range 总数）。
- (b) **改写覆盖面：代码层已全覆盖（本轮加证据）**：
  EXT-X-KEY / EXT-X-MAP / EXT-X-MEDIA / EXT-X-PART 的
  URI="..." 与独立行地址走同一条改写路径，本轮起改写时
  记录每个子地址的角色并写进日记——真机复测时若某个子
  请求没出现或角色不对，日志可直接证伪/坐实。
- (c) **响应体编码：基本排除**：URLSession 数据任务对
  Content-Encoding: gzip/br 自动解压后再交数据，协商型
  压缩不会把压缩字节配错头给 AVPlayer；若是无编码头强塞
  gzip 的异常形态，整表路径会先撞上「播放列表不是文本」
  的自有错误而非 Cannot Open。本轮在该分支补记头字节
  （1F8B 即 gzip 残留），下次出现即可定性。
- (d) **重定向/206 透传：查出真 bug（已修）**：Range 只在
  `dataRequest.currentOffset == 0` 时才发——但新数据请求
  的 currentOffset 一开始就等于 requestedOffset，偏移请求
  实际从不带 Range，整段数据被塞到错误偏移，字节错位
  足以让资产打不开。已改为按 requestedOffset 发 Range；
  服务器回 200 不理会 Range 时，喂数据前先丢弃等长前缀
  对齐偏移。重定向贴头逻辑原样保留。
- (c2) **新增正文嗅探（已修，Cannot Open 的另一头号嫌疑）**：
  地址无 .m3u8 后缀且 Content-Type 含糊（如 octet-stream）
  的播放列表此前不转整表，原始列表字节直通 AVPlayer 且
  子地址不改写——要么不被认成列表、要么子请求绕开代理。
  现在流式路径先攒字节嗅探 #EXTM3U：命中且整表 200 则
  转整表改写；命中但只有 206 分段则取消后整表重拉。
  整表收尾另加 #EXTM3U 内容校验（对齐 Go
  fetchMediaPlaylist），200 回 HTML 错误页不再伪装成
  列表交给播放器。
- (e) **直连兜底（已加）**：恢复阶梯新增一档——代理打开
  失败后先绕开代理、用 AVURLAsset + headers 直连试一次
  （同时是定位对照：直连能开即问题在代理层），仍失败才
  进原恢复预算，最终错误把代理与直连两次原文合并呈现。

**待真机验**：点集后看日记的「播放计划 → 子请求序列」
是否走到分片 200；若仍 Cannot Open，日记里的播放器错误
domain/code 与 errorLog 事件即下一步定位依据（例如错误
集中在密钥子请求 = (b) 细分问题；直连能开 = 代理层问题）。

## 修复轮 5（2026-11-27）：直链媒体格式定性

真机深日志（原生 1.3 build 3）：该集是直链文件
（v5-daily-cm-dj-reading-video.qznovelvod.com，无扩展名，
约 4.9MB / 63 秒）。取流与传输已通，但 AVPlayer 在解析
文件头阶段拒收：代理路径 -11829（AVErrorFileFailedToParse，
"This media may be damaged."，underlying NSOSStatus
-12848），直连路径 -11800 / -12155；同一计划被恢复阶梯
整体重试十余次、每次结果完全相同——确定性失败。
本轮先把格式钉死，再按定性分流，不盲改播放器。

### 格式指纹探针（任务一）

直链计划在 load 时并发发一次探针（MediaFormatProbe）：
用宿主传输（计划凭据头 + 应用代理设置）对目标发
Range: bytes=0-15 请求，只读 16 字节，结果记进播放
调试日记并同步一行摘要到播放失败页。日记行样例：
`格式探针：状态 206 · Content-Type application/octet-stream · 头字节 46 4C 56 01 … · 判定容器 FLV（系统播放器不支持）`。
魔数判定：FLV = 46 4C 56；MP4 = 偏移 4 处 ftyp；
MPEG-TS = 首字节 47；Matroska = 1A 45 DF A3；其余
为未知。探针失败只记一行、不阻断播放。代理路径的
contentInformation 应答实际填的 UTI 也按资源记一行
（流式：由源 Content-Type 映射，映射不出记「未填 UTI」；
播放列表：com.apple.mpegurl）。

### 确定性失败不再风暴重试（任务二）

新增格式类分类（PlaybackEngine.isFormatFatalError）：
AVFoundation -11829 / -11828 / -11853，或错误链带
-12848，或探针判定容器不受支持——任一命中即定性。
定性后同一计划最多再重取 1 次确认（防单次误判），
不再进 6 次恢复阶梯；网络类 / 403 类维持原退避阶梯
不变。确认重取走同一条取址通道（scheduleRecovery），
靠 inRecoveryChain 标记让 load 不重置计数（重取的
新签名地址每轮都不同，不能靠地址判新旧）。

### 定性文案（任务三）

探针判定为 FLV / Matroska 时，失败页与日记直接写
「该视频是 <FLV> 格式，系统播放器不支持此格式」，
不再用笼统的「视频打开失败」；错误码已定性但容器
未知时写「文件格式不受支持或文件头损坏」并说明
重复获取地址不会改变结果。本轮不引入新播放器内核、
不写转封装器——定性回报后由用户定方向。

**待真机验（build 4）**：点同一集，看日记的「格式
探针」行——FLV 则方向定为换内核/转封装（待用户定）；
若为 MP4 ftyp，则下一轮查品牌（isom/avc1 等）、
编码（AV1/HEVC 变体）、moov 位置与盒子结构，
验证办法依次为：探针扩展读 ftyp 品牌字段、errorLog
更深字段、样本文件离线 ffprobe（需先把文件落盘）。

### 双内核全兼容 + 内核记忆（用户 2026-11-27 16:00/16:05 拍板，1.4）

用户定方向「最好整个兼容的」+「内核选择要带记忆」，
同轮落地（版本升 1.4）：

- **选型**：KSPlayer 2.3.4（SPM exactVersion 锁定；
  其 FFmpegKit 依赖按其清单解析 6.1.x）。许可证
  GPL（KSPlayer 默认 GPL 版）——本项目本身 GPLv3，
  相容；新版 5.x 的核心是二进制 xcframework 且
  GPL 版不含 iOS 真机切片，故用源码构建的 2.3.4。
  强制内核：KSOptions.firstPlayerType = KSMEPlayer
  （FFmpeg 内核），secondPlayerType = nil（关掉它
  自带的二线切换，失败统一回引擎路由）。凭据头经
  KSOptions.appendHeader 透传（FFmpeg formatContext
  的 headers 选项），与系统内核的资源代理互为独立
  的两条带头路径。
- **路由（引擎内，每次 load 决策并记日记）**：
  ① 来源有内核记忆 → 先用记忆的内核；
  ② 没记忆 → 系统内核先行，指纹探针判定容器不受
  支持时不等失败、直接切软件内核（探针只作首次
  定性）；③ 任一内核打开失败/格式拒收 → 自动换
  另一个内核同计划再试；④ 两个都失败 → 回到原
  失败流程（格式类仍只确认重取 1 次）。只有播放
  列表文本、没有真实地址的计划进不了软件内核，
  固定系统内核。
- **播成功判定（写记忆的标准）**：进入 ready 且
  播放位置越过起始位置 1 秒以上——不是「打开没
  报错」就算数。命中后按来源落盘 kernel-memory.json
  （键：模块/来源 id，无 id 时用主机名），日记记
  「路由：X 内核播成功，已记住」。「我的 → 诊断」
  有内核记忆卡片：逐来源列出当前记住的内核，可
  一键清除。
- **控件层共用**：软件内核表面（SoftwarePlayerView）
  只出画面；播放/暂停/进度/倍速/长按倍速/截图都经
  引擎的 SoftwareKernelControlling 通道转发，进度、
  缓冲、结束、卡顿看门狗由内核回调写回引擎，播放
  页原有的单层控件、弹幕层（读引擎进度）、选集与
  清晰度切换在软件内核下照常工作。
- **软件内核下的差异（如实记，不假装）**：
  画中画不可用（KSPlayer 的 Metal 渲染层没有系统
  PiP 通道；顶栏/工具栏/设置面板的 PiP 入口与回
  后台自动 PiP 只在系统内核下出现）；画面调节
  （亮度/对比度/饱和度，AVPlayerItem 视频合成）
  不生效；画面比例只近似映射到内核的三种
  contentMode（等比/裁切/拉伸），4:3、16:9 固定
  比例盒无对应实现；字幕/音轨切换面板读的是
  AVPlayer 的媒体选项组，软件内核下为空（KSPlayer
  自身的字幕渲染不在本页控件范围内）。

## 修复轮 6（2026-11-27）：软件内核可观测 + 失败闭环 + 黑屏审计 + 安全区定位（1.4 build 6）

真机证据（1.4 build 5）：17:10 一集系统内核格式拒收 →
换软件内核 → 日记记「软件内核播成功，已记住」；用户
实际全程黑屏，后面三集同样黑屏且日记无成功无失败行
（约 40 秒后用户手动换集）。逐项审计结论：

### 黑屏审计（第一优先级）

- **假阳性机制（已证实）**：MEPlayerItem 的
  currentPlaybackTime = mainClock().time - startTime，
  是墙钟推算，与帧渲染完全无关；旧「播成功」判定只看
  ready + 位置推进，于是解码时钟一走就记了成功、还
  写了内核记忆，后续集集按记忆直奔软件内核黑屏。
- **挂载链（KSPlayer 2.3.4 源码核实）**：KSMEPlayer 在
  init 即建好 videoOutput（默认 MetalPlayView），
  player.view 即它；本 App 强制 KSMEPlayer 且关二线
  切换，player 实例不换、渲染视图恒为同一实例。
  旧 host() 仅 frame + autoresizing 挂一次（容器首帧
  bounds 为零时挂入）、无约束、无入窗复核、无上屏
  证据采集——视图是否真进 window、frame 是否非零，
  App 侧一无所知。**改**：约束钉满容器；容器入窗时
  复核挂载并记一行视图状态；每次状态变化仍复核。
- **错误被吞（已证实）**：KSPlayerLayer 先置
  state .error、随后才发 finish(error)；旧 coordinator
  去重让先到的 .error 抢报，finish 里的真错误
  （KSPlayerErrorDomain + 底层 AVError）被丢弃。
  **改**：.error 先延迟 0.5 秒等 finish 的真错误，
  等不到才报笼统文案。
- **成功判定改严**：软件内核记「播成功」/ 写内核
  记忆必须同时满足——进入 ready、位置越过起点 1 秒、
  首帧已渲染（MetalPlayView.pixelBuffer 非空，即
  渲染视图真拿到过解码帧）、视图在 window 内且
  frame 非零且未隐藏。就绪 5 秒后仍不满足上屏条件
  时记「软件内核在播但画面未上屏（视图状态：…）」
  并触发一次强制重挂自愈。首帧时刻另记一行视图
  状态（window/frame/hidden/父视图链）。

### 软件内核全程落盘（与系统内核侧同格式）

状态变化逐条记（连续重复去重）：`软件内核状态：
preparing / readyToPlay / buffering / bufferFinished
/ paused / playedToTheEnd / error`；失败记错误全文：
`播放器错误[软件]：KSPlayerErrorDomain code 2` +
userInfo 逐行（含底层 AVError 的 FFmpeg 原始码与
av_strerror 文本，地址脱敏）；每 10 秒一行心跳
（位置/总长/缓冲/已上屏或未上屏）；入窗一行视图
状态；用户退出播放页记一行当时状态（内核/阶段/
位置），把「没等完」与「真失败」区分开。

### 软件内核失败进闭环

失败先分类：错误全文里正则辨认 `Server returned
(\d{3})` → HTTP 类；NSURLError 域或超时/连接类
文本 → 网络类；Invalid data / moov not found /
decoder not found 等或 KSPlayer 码 5/9/17 → 格式类；
其余未分类。接法：HTTP/网络类不换内核（这类 CDN
的签名地址逐请求被拒是已知特性，同一地址换内核
同样被拒），走原恢复阶梯重新取址（退避 0.8/1.5/
2.5/4/6 秒、预算 6 次/3 刷新沿用），阶梯重开时按
记忆/探针重新路由；加载超时（30 秒）与无推进
卡死（20 秒）按网络类同样进阶梯；格式类才换另
一内核；未分类沿旧行为（没试过系统内核先换它）；
双内核都败或预算耗尽才落失败页，失败页呈现软件
内核的真实错误原文。

### MP4 结构探针（日志级，不改路由）

格式探针判定 MP4 后并发跑：先拉头部 64KB 解析
顶层盒子（ftyp 主品牌 + 兼容品牌列表）；moov 不在
头部时按 Content-Range 总长拉尾部 128KB 定位；
解析 trak（hdlr 定轨道、stsd 首条目给编码类型、
视频条目带宽高）。日记样例：`结构探针：ftyp 主品牌
isom · 兼容 isom/iso2/avc1/mp41 · moov 在头部
（偏移 40）· 视频 avc1 1280×720 · 音频 mp4a`。
专为解释 -12848 在品牌/编码/盒子哪一层拒收、给
后续对齐轮留档；拉取或解析失败只记一行结论。

### 播放页安全区定位（用户截图追加）

竖屏顶栏贴状态栏、底部选集条压 Home 指示条的根因：
chrome 的 GeometryReader 自带 ignoresSafeArea，其
proxy.safeAreaInsets 恒为 0，旧版 padding 实际为
0/2pt。**改**：顶栏、底部控件块、选集条、徽章与
锁钮的定位一律改读 UIKit key window 的
safeAreaInsets（windowSafeInsets 助手，不经
SwiftUI 安全区传播、恒为设备真实值），GeometryReader
只保留取尺寸/判横竖屏的职责。

**待真机验（build 6）**：点第 134 集，预期日记出现
「软件视图已入窗 → 软件内核状态序列 → 软件内核
首帧已渲染（视图状态：…）→ 路由：软件内核播成功」
且画面真出画；若仍黑屏，日记会有「在播但画面未
上屏」行或状态序列停在哪一步的实据。竖屏播放页
顶栏应落在状态栏下方、选集条在 Home 指示条上方。

## 修复轮 7（2026-11-27）：软件内核改走本机回环代理取流（1.4 build 7）

真机证据（1.4 build 6）：路由与视图都对——软件视图
已入窗、父链完整、frame 402×874、hidden false，
但状态 preparing → readyToPlay → buffering 后心跳
恒「位置 0 / 总长 63 · 缓冲 0 · 未上屏」，8 秒后
状态自行变 paused，用户退出时位置仍 0。定性：
**不是显示问题，是 KSPlayer 自有网络层没取到数据**
（对照：App 自有传输对同一地址格式探针 206 正常）。
FFmpeg 的 HTTP 实现与这类 CDN 的相性问题（请求头/
连接形态）无从在内核侧修，改让它不联网：

### 回环媒体代理（LocalFileServer 扩展）

- 原本地文件服务新增 `/proxy/<token>` 路由：引擎
  在切软件内核时把远端直链计划注册进去（远端地址
  + 计划凭据头 + 来源 id），内核只打开
  `http://127.0.0.1:<port>/proxy/<token>`；token 后
  带子路径时按注册地址的目录解析（播放列表相对
  分片经回环回来时的兜底）。代理起不来时回退直链
  并记日记。本地文件计划与远端播放列表（.m3u8）
  不走代理（前者无需取流；后者 FFmpeg 按列表地址
  自行拉分片、直连时凭据头全局生效）。
- 取流（MediaProxyFetch）与系统内核/模块桥同一套
  宿主传输：计划凭据头逐字带上、重定向时补回；
  Range 透传，响应流式转发（缓冲超 1MB 暂停远端
  任务做背压）；**传输变体阶梯**（标准会话 → 全新
  临时会话 → 临时会话 + TLS 最高 1.2，连接级失败
  才换、成功变体按主机记住）；**403 退避重试**
  （0.8/1.5 秒、2 轮，耗尽才把真实 403 转发给
  内核、由引擎失败分类进恢复阶梯重取址）；连接级
  彻底失败回合成 502，让内核拿到可分类的状态。
- 内核侧拿到的请求已清空凭据头（代理在远端侧
  注入），内核记忆/路由仍按原始计划记账。

### 可观测补记

- 代理每次远端请求进日记：403 退避、变体切换、
  传输失败/中断逐个记；成功完成按注册采样（首个
  + 每 25 个）记一行 `媒体代理：无扩展名资源@<主机>
  Range bytes=… → 206（第 N 个，X 字节）`。
- 软件内核 paused 补触发来源：状态行记
  `paused（App 指令）` 或 `paused（内核自身触发）`
  ——引擎经控制通道下达的暂停由 coordinator 置位
  标记、状态回调消费，其余即内核自身。
- 缓冲首次越过 0 单独记一行「软件内核缓冲推进：
  已缓冲 X 秒」——取流活过来的最早证据，与恒 0
  挂起一眼可分。
- MP4 结构探针补记尾部拉取的 HTTP 状态：moov
  定位失败的收尾行带「尾部拉取状态 403 / 未拿到
  响应」，能区分被拒与真不在窗口内；头部状态
  同步记进头部收尾行。
- 「播成功」判定维持 build 6 严标准（首帧渲染 +
  视图上屏 + 位置推进），不放宽。

**待真机验（build 7）**：点《全球死考》任意一集，
预期日记出现「路由：软件内核改走本机回环代理
取流」→ 媒体代理取流成功行 →「软件内核缓冲
推进」→「软件内核首帧已渲染」→ 真出画；若代理
远端取流被拒，日记会有 403 退避与最终状态原文，
不再是缓冲恒 0 的无声挂起。

## 修复轮 8（2026-11-27）：FFmpeg 日志接入 + 结构探针盒子步进（1.4 build 8）

真机证据（1.4 build 7）：回环代理取流 206 成功、
整集 63 秒全部缓冲完、视图在屏，仍零帧零进度、
无任何错误行——数据、视图、网络全部排除，故障
在 KSPlayer/FFmpeg 内部解码环节且它全程沉默。
本地另查：安装包内 FFmpeg 为全量静态链接，
H.264/H.265/AV1 解码器俱全，「缺解码器」基本
排除。本轮只加诊断，不改播放路径：

### FFmpeg 日志桥（SoftwarePlayerView）

- 口子（KSPlayer 2.3.4 源码核实）：MEPlayerItem
  首次初始化时已用 av_log_set_callback 把 FFmpeg
  的 av_log 全量转发进 KSLog（级别数值与 LogLevel
  逐值对齐），出口是 `KSOptions.logger`
  （LogHandler 协议）+ `KSOptions.logLevel`。
  本桥把 logger 换成自家实现、级别提到 .info，
  无需碰 av_log_set_callback 本身。
- 策略：软件内核会话期间（引擎切软件内核开
  会话、切回系统内核/表面拆除关会话），av_log
  转发（来源文件固定 MEPlayerItem.swift）以
  「FFmpeg：」前缀进日记——warning 及以上全量、
  info 每会话前 100 行封顶、verbose 及以下不收、
  连续重复行折叠计数；KSPlayer 自身 Swift 日志
  只收 error 及以上（前缀「KSPlayer：」，解码
  失败多走这条）。地址按既有口径脱敏（完整
  地址 → 类型@主机），单行截断 300 字。
- 附带：软件内核就绪时把内核选中的流信息打
  一行（每条视频/音频轨的编码名、像素格式、
  分辨率、帧率、码率与已选状态 + 总长）——
  「无视频流」本身即定性结论。

### 结构探针改盒子步进（PlaybackEngine）

- 旧版头部 64KB + 尾部 128KB 两窗口都定位不到
  moov（build 7 真机尾部拉取 206 成功、字节数
  足，确认 moov 在文件中部，窗口法失效）。
- 新版从文件头按盒子链步进：读盒头（首步
  64 字节兼读 ftyp 品牌，后续每步 16 字节）
  → 按 size 跳下一个，64 位 largesize 与
  size=0（延伸到文件尾）都处理，每步一次小
  Range，最多 64 步；服务器无视 Range 回 200
  时首步转整文件本地步进。找到 moov 后整段
  拉回（上限 4MB）解析 trak→mdia→minf→
  stbl→stsd。
- 解析补报：视频样本条目的子盒 avcC/hvcC
  有无、加密盒 sinf/schm/tenc 与 stbl 的
  senc 有无（条目类型 encv/enca 本身也会
  直接出现在编码名里）。失败收尾行写明卡在
  哪个偏移/哪一步（如盒头拉取状态、盒身
  拉取失败），不再只有「未定位到」。

**待真机验（build 8）**：点《全球死考》任意
一集，预期日记新增三类证据——「FFmpeg：…」
日志行（打开/解码环节的原话）、「软件内核
流信息：…」一行、结构探针给出 moov 真实偏移
与视频条目类型（含 avcC/加密盒结论）。三者
合起来应能定死零帧零进度的根因，再决定下一
轮怎么修。

## 修复轮 9（2026-11-27）：变体审计 + 加密变体处理（1.4 build 9）

**根因定死（build 8 真机日记）**：结构探针盒子
步进实测该集文件——moov 在偏移 28（大小
108747），**视频条目 encv 1280×720（hvcC 有、
sinf/schm/tenc/senc 全有）、音频 enca（senc
有）：这是 CENC 加密的 MP4**。FFmpeg 满屏
「Invalid NAL unit size / Error splitting the
input into NAL units」正是把加密样本当明文
解的结果；系统内核 -12848「媒体损坏」同因。
一个下午所有黑屏都是这一个原因：当时计划选中
的**变体 9 是加密流**，任何没有密钥的通用播放
器都解不开，与网络/视图/内核选型无关。本轮
全部为宿主通用行为，不碰模块文件/module-config/
签名逻辑，不从任何外部来源提取密钥：

### 变体审计（PlaybackEngine）

- 每次 load（本地文件除外）把计划全部可播变体
  列为审计目标（按计划顺序编号 #1…，所选地址
  不在变体表时补隐含目标占首位），用结构探针
  逐个探（同地址去重、并发），一行一个结论：
  「变体审计：#N 标注 @主机 → 加密（视频 encv ·
  音频 enca · 方案 cenc · 默认 KID 有）/ 明文
  （视频 hvc1 · 音频 mp4a）/ 未判定（原因）」；
  播放列表文本变体记「不做盒子探针」。所选变体
  额外落完整结构行（与旧版单探针同细节），审计
  覆盖所选地址时格式探针不再重复起结构探针。
- 结构探针结论改结构化（Findings/TrackInfo）：
  除日记行外带每轨条目类型/加密判定；结论行补
  tenc 的方案名（schm 的 scheme_type，如
  cenc/cbc1）与默认 KID 有无——**只记有无，
  KID 值只判 16 字节是否全零、从不取出落盘**。
  探针实例改自持（start 后 retain、结论送达后
  释放），并发审计无需调用方逐个持有。

### 计划字段审计（ModuleProvider）

- resolveMedia 出计划后记一行字段名清单：
  外层键、变体键（并集）、凭据键（并集）——
  **只记 key 名，任何值都不读不记**。
- 字段名命中疑似解密相关子串（key/kid/drm/
  pssh/license/decrypt/cenc/widevine/fairplay）
  时另记一行「发现疑似解密相关字段名 […]
  （只记名不取值，本轮不使用）」——本轮不
  接线、不使用，等定夺。

### 明文优先选择（PlaybackEngine）

- 触发条件：计划有 ≥2 个不同直链地址。打开前
  先门控（并发探全部变体，整体 12 秒超时按原
  计划打开）：所选变体明文/未判定 → 原计划开；
  所选加密且存在明文变体 → 自动改选序号最靠前
  的明文变体，记「变体 X 为加密流，改选明文
  变体 Y」；全部直链变体均加密且无播放列表
  变体兜底 → 不进恢复阶梯、直接如实失败，
  日记与失败页均写「该集所有变体均为加密流
  （encv/enca），通用播放器无密钥不可解」。
- 判定依据只有 stsd 条目类型这一通用容器事实，
  无任何来源/模块特判；未判定永不当明文用。
  改选后 currentRequest 以最终打开的请求落定，
  内核记忆按其所属来源记账，口径不变。

### FFmpeg 日志降噪（SoftwarePlayerView）

- 折叠改按「数字归一化文本」认同类：同类只落
  首条、其余计数，汇总在下一条不同日志前/会话
  结束/计数冲 100·1000·10000 时落盘。旧版逐字
  连续折叠对 NAL 类错误（每条数字都不同、两类
  交替）完全失效、刷爆 500 条日记环的问题解决。

**待真机验（build 9）**：点《全球死考》任意
一集，预期日记先出「计划字段审计」一行与逐
变体审计行；若同集有明文变体，会记改选行并
按明文变体打开（应出画）；若全加密，失败页
直接是如实文案。字段审计若报出疑似解密字段
名，只报存在、等定夺，不在本轮使用。

## 修复轮 10（2026-11-27）：计划自带密钥接线 + 选流规则对照（1.4 build 10）

新事实（用户 2026-11-27 19:14 亲口确认）：同一集在老版 Flutter 2.0.4 现在就能播，且模块计划里自带钥匙。代码对照（老版 `~/workspace/guoapp-lvguo`）把链路定死：

- **密钥链路（老版）**：模块 resolveMedia 返回的媒体字典带 `cencKey` 字段（Go `jsMedia.CENCKey []byte`，JSON 形态为 base64 串），**每条变体各带各的**；Go 核心 `nativeOpenPlayback` 把所选线路的 CENCKey 转 hex 写进扁平计划的 `decryptionKey`；Dart `PlaybackPlan.decryptionKey` 透传；mpv 打开时经 `demuxer-lavf-o` 带上 `decryption_key=<hex>`——即 FFmpeg mov 解复用器的标准解密选项。原生移植的漏点：`MediaPlan.parse` 从来没读 `cencKey`，密钥在解析层就被丢掉，两个内核都只能把加密样本当明文解——这才是 build 8 满屏 NAL 红字与系统内核 -12848 的完整解释（轮 9 的「无密钥不可解」只对了一半：钥匙一直在计划里，是宿主没接）。
- **选流规则对照**：老版 Go `nativePlaybackChoices`——候选 = 外层 + 全部变体（仅 http(s)、按 地址+Referer+双钥 去重），**按画质稳定降序**，用户在播放偏好里指定了画质且该画质存在时先过滤到该画质，默认开第 0 条（最高画质），恢复「下一条线路」按同序递增。原生 `MediaPlan.parse` 默认规则同为「可播变体中画质最高」，**默认路径两边等价**（原生选到变体 9 不是选错，是选中了加密的那条且没带钥）。差异仅一处：老版的「指定画质过滤」一档原生播放侧暂无对应偏好项，本轮只记差异、不新增设置项。
- **三条规则的关系**：选流规则（老版口径）决定「选哪条」；密钥随所选变体走、带钥打开（本轮接线，优先级最高）；明文优先（轮 9）只是所选变体**无密钥**时的兜底。优先级：所选带钥 → 原样带钥打开（软件内核）；所选无钥且加密 → 改选明文变体；无明文 → 改选自带密钥的加密变体；全加密且无任何密钥 → 如实失败。

本轮实现（全部宿主通用行为，不碰模块文件/module-config/签名逻辑；密钥只从模块计划数据里取）：

- **解析**（Modules/ModuleModels.swift）：`MediaVariant`/`MediaPlan` 新增 `decryptionKeyHex`；`variant(from:)` 读 `cencKey`（变体缺时回落外层，同凭据口径；`decryptionKey` hex 串作兜底字段名），经 `cencKeyHex` 归一化——只接受能严格解出的 16 字节（32 位 hex 串 / base64 串 / 字节数组），与 Go 的 `[]byte` JSON 解码 + hex 转写等价。
- **传递**：`DramaDetailView.requestFromPlan` 把密钥写进 `PlaybackVariant`/`PlaybackRequest`（`withVariant` 改选时随新变体走）。
- **路由**（Player/PlaybackEngine.swift `openWithRouting`）：请求带密钥且非本地 → 固定走软件内核（记日记「路由：计划自带密钥，加密流固定走软件内核（系统内核无 CENC 解密口）」），优先级高于内核记忆；`startSoftwareKernel` 落一行「计划自带密钥：有，已使用（随软件内核打开传入）」。
- **注入**（Player/SoftwarePlayerView.swift `makeOptions`）：`KSOptions.formatContextOptions["decryption_key"] = <hex>`——KSPlayer 2.3.4 的 MEPlayerItem 把 formatContextOptions 原样喂给 `avformat_open_input`，与 mpv 的 demuxer-lavf-o 同一选项。回环代理路径下内核打开的是代理地址、字节流不变，解密照常生效。
- **门控调整**（轮 9 的 `runVariantGate`）：所选加密但自带密钥 → 不改选、按原计划开；全加密失败定性新增「无任何变体带密钥」前提；审计行对带钥的加密变体追加「计划自带密钥：有」。
- **选流依据日志**：load() 落一行「变体选择：#N 标注（与老版一致的选流规则：可播变体中画质最高）」。
- **字段审计调整**（Modules/ModuleProvider.swift）：`cencKey`/`decryptionKey` 列为已知密钥字段，单独记「含计划自带密钥字段 […]（值不记录，随所选变体使用）」；其余疑似字段维持只报存在、不使用。
- **红线**：密钥值绝不进日记、失败页、落盘文件；日记只记「有/无/已使用」。本轮未覆盖：下载侧的 CENC 处理（老版下载转码带 `-decryption_key`，原生下载链路未接，后续轮次处理）。

待真机验：装 build 10 播同一集——预期日记出现「计划字段审计：含计划自带密钥字段 [cencKey]」→「变体审计：#N … → 加密（… · 计划自带密钥：有）」→「路由：计划自带密钥，加密流固定走软件内核」→「计划自带密钥：有，已使用」，且出画有声。若仍无画，看 FFmpeg 行是否还报 NAL 错误（报 = 密钥形态与预期不符，把审计行与字段审计行发回）。

## 修复轮 11（2026-11-27）：播放页四项 + 云盘播放链审计 + 资源页三项 + 下载两项 + 夸克网盘（1.5 build 1）

版本口径：本轮起版本号迭代为 **1.5**、build 重置为 **1**。范围冻结为用户 2026-11-27 19:40–19:52 下达的 11 项；云盘刮取片库（爆米花式）不在本轮，单独排后续轮次。逐项状态如下（「代码已通」只代表代码侧，真机结论以用户实测为准）：

1. **弹幕锚定画面矩形**（代码已通）：旧版弹幕层铺满全屏，竖屏 letterbox 时飘进黑边（真机截图压到标题栏上方）。改为锚定视频实际渲染矩形——系统内核用与 `PlayerContainerView.frame` 完全相同的公式（fit + presentationSize）；软件内核按其 contentMode 对 naturalSize 的等比规则算（fit→等比适配、crop→等比填充可溢出、stretch→全屏），尺寸由 coordinator 在 readyToPlay 时从 `KSMEPlayer.naturalSize` 发布到引擎（`softwarePresentationSize`）。尺寸未知时回退全屏（不丢弹幕）。弹幕轨道/速度等行为未动。
2. **竖屏上下滑切集**（代码已通）：Flutter 竖屏页本体是整页竖向 PageView，上下滑恒为切集；原生旧版把切集藏在设置仲裁后（默认被亮度/音量挡住），表现为手势缺失。改为：竖屏 + 多集会话（canNext/canPrevious 任一成立）时竖滑优先切集，阈值 60pt、提示文案与松手生效沿用既有切集实现，切集走既有选集/恢复链（带钥集数照常带钥）；横屏保持原仲裁（亮度/音量设置优先，其次「滑动切集」设置）。单集/无会话时竖滑仍是亮度/音量，不误伤。
3. **控件自动隐藏**（代码已通）：时长本来就是对齐 Flutter 横屏页的 3 秒；真机「太快」的根因是到点守门不看面板状态——菜单/sheet 里刚操作完控件立刻消失。本轮：到点守门加「设置/选集面板打开、缓冲中不隐藏」（与 Flutter player_surface 的守门口径一致），守门不过顺延一个周期；倍速/清晰度/画面比例/定时菜单的选择、设置与选集面板关闭、打开设置面板等交互一律重新计时。暂停时不隐藏（原有行为）。
4. **软件内核小窗**（代码已通，真机待验）：KSPlayer 2.3.4 的 KSMEPlayer 自带基于 `AVSampleBufferDisplayLayer` 的 PiP 控制器（`KSPictureInPictureController`，内容源是渲染视图的 displayLayer）。新增 `SoftwarePiPBridge` 接管该控制器的 delegate 并直接调系统 `startPictureInPicture()`——不用 KSPlayerLayer 的 `pipStart`（它会把 delegate 抢成 layer 自己、其恢复回调不调 completionHandler、还会动视图控制器栈，与本页 fullScreenCover 形态冲突）。播放页三处小窗入口（顶栏/竖屏集数条/横屏工具栏）、设置面板小窗项、回后台自动小窗全部按活动内核分发。恢复 UI 时播放页仍在，直接 completionHandler(true)。小窗中退出播放页：coordinator 的 teardown 自动延迟，引擎与小窗桥由 PlaybackKeepAlive 托管，小窗关闭后暂停并真正拆除（与系统内核同口径）。**限制与诚实边界**：小窗帧源是内核的 displayLayer——只有内核走 displayLayer 渲染通路时才有帧；若真机上启动失败，系统回调 failedToStart，本桥记日记并 toast「小窗启动失败」，不假装成功。页面退出后的小窗续命是尽力而为（best-effort），以真机结果为准。绝不用系统内核冒充（加密流进不了系统内核）。
5. **移动云盘播放链审计**（审计完成，无代码改动）：逐环对照 Flutter 2.0.4 核对原生链——WebView 登录探活（候选凭据逐个 `list(nil)` 探活通过才返回）→ 表单以 native 模式保存 → `createFileSourceClient` 分发 MobileSourceClient → /file/list 列目录、/file/getDownloadUrl 取址（cdnSwitch 时 cdnUrl 优先）→ 视频扩展名识别集合与 Dart 一致 → 点按视频走 target 现取地址进播放页（不缓存旧地址，续播/切集/历史恢复都重新 target）→ FilePlayTarget 两边都不带多余请求头。代码链已通；**真机登录与点播一条云盘视频待用户验**。
6. **资源页动作直达**（代码已通）：对齐 Flutter `_InstalledCard`——「设为当前」（checkmark 圆图标按钮，仅未启用/已是当前时不出现，可用性不足时禁用）与「卸载」（垃圾桶图标按钮，恒显示）直接摆在模块卡片的动作行，不再藏进省略号菜单；启用开关仍在行尾；卸载仍走原有确认弹窗（文案未动）。
7. **添加模块入口**（代码已通）：站源组加「添加模块」按钮，打开「添加站源模块」面板，两条路与 Flutter 添加对话框一致——「选择本地文件」（系统文件选择器读 zip → `installPackage`，与 URL 安装同一条链）与「输入下载地址」（既有 `installFromURL`）。空状态文案同步对齐 Flutter。
8. **删除示例模块入口**（已完成）：资源页「安装内置示例模块（假数据）」按钮、`ModuleStore.installSampleModule()`、`Modules/SampleModule.swift` 一并移除，全仓无残留引用。
9. **下载可指定文件夹**（代码已通）：存储页「下载位置」新增「自定义文件夹…」——系统文件夹选择器选目录，security-scoped 书签（base64）与文件夹名落盘 resource-settings.json，重启后 DownloadManager 在 init 时解析书签并持有访问，下载落到 `<所选文件夹>/downloads/…`（与内置位置同一内部布局，迁移走既有 relocate 流程）。书签解析失败/无权限时回落应用内部存储，存储页红字提示 + 日记留痕，不静默；书签过期（stale）时按解析地址继续用并记日记建议重选。换选文件夹时旧访问保留到迁移完成，避免复制读不到旧目录。
10. **下载文件命名规则**（代码已通）：站源集数下载的保存名为 `剧名-第X季-第X集`（季号仅当章节原始数据带 season 类字段时）/ `剧名-第X集`；剧名缺失回落集标题，再缺回落旧规则（直链尾名/HLS 的 media.mp4）。扩展名沿用实际文件（直链尾名扩展名、HLS 合并产物为 .mp4；HLS 未合并成功的分片形式仍为 playlist.m3u8，不适用本规则）。文件名非法字符（`/ \ : * ? " < > |` 与控制字符）清洗为下划线并截断 120 字。重名不覆盖：每个任务有独立任务目录（downloads/[分组/]<任务ID>/），同名文件天然隔离。覆盖范围：站源集数下载（走 DownloadManager 的 enqueueStation 链）；文件源/云盘下载走同一下载链但条目没有剧名/集号元数据，按回落规则保留原文件名。
11. **新增夸克网盘原生文件源**（代码已通，真机待验）：与天翼/移动同级——类型注册（列表顺序在移动之后）、添加表单（恒原生模式，不提供 WebDAV 选项，夸克无官方 WebDAV）、同一套 WKWebView 登录骨架（pan.quark.cn 登录、捕获 Cookie 整段、候选凭据以列目录探活）。客户端按 OpenList 公开驱动 drivers/quark_uc 的 Quark 配置逐项核对：基址 `https://drive.quark.cn/1/clouddrive`、查询 pr=ucpro&fr=pc、列目录 GET /file/sort（根 fid "0"、metadata._total 分页、file=false 为文件夹、文件名 HTML 反转义）、取址 POST /file/download（`{"fids":[fid]}` → download_url）；播放/下载地址带齐 Cookie + Referer(https://pan.quark.cn) + 驱动同款桌面 UA。已知边界：驱动会从响应 Set-Cookie 滚动刷新 __puus，本版未做凭据回写，Cookie 过期需重新登录（与其它实验性网盘同口径）。验收：代码链已通；真机登录与点播待用户验。

待真机验清单：① 播一集带弹幕的剧，竖屏看弹幕只在画面内飘；② 竖屏上下滑切集（多集剧）；③ 播放中点开倍速/清晰度菜单选一项，控件应在约 3 秒后才隐藏、暂停时不隐藏；④ 加密流（软件内核）点小窗按钮进小窗、恢复全屏、及小窗中退页后续播/关闭行为，日记查「软件内核小窗已开始/已关闭/启动失败」；⑤ 移动云盘点开一个视频文件应直接播放；⑥ 资源页卡片上直接点「设为当前」/「卸载」，「添加模块」里分别用本地文件与 URL 各装一次；⑦ 存储页选自定义文件夹后下载一集，文件应落在所选文件夹；⑧ 下载文件名应为「剧名-第X集」形态；⑨ 添加夸克网盘源，网页登录后能列目录、点视频播放。

## 修复轮 12（2026-11-28）：1.5 真机四缺陷修复 + 两项用户拍板（1.6 build 1）

版本口径：本轮起版本号迭代为 **1.6**、build 重置为 **1**。来源：用户 2026-11-28 实测 1.5 后报四缺陷；两项数值/缺省（第 2 项时长、第 3 项默认开）为用户 2026-11-28 01:01 亲口拍板。逐项状态如下（「已修」只代表代码侧改完，真机结论以用户复测为准）：

1. **软件内核小窗不行**（已修，待真机验）：根因在 KSPlayer 2.3.4——KSMEPlayer 的 PiP 控制器懒建，且会在格式落定/切集/码率变化时被整只换新（`DisplayLayerDelegate.change(displayLayer:)` 换掉控制器）；原生 `SoftwarePiPBridge` 只在 attach 与 readyToPlay 抓一次且 weak 持有，旧控制器被替换后桥的弱引用变 nil，新控制器没人接 delegate、没人观察 isPictureInPicturePossible、自动启动标志也留在旧控制器上，表现为按钮不出现或点了没反应。改：桥新增 `controllerProvider` 现取现用 + `refreshController()` 身份核对 + `liveController()`，coordinator 注入 provider 并在每次内核状态回调与进度回调里调 `refreshController()` 重新接管（delegate + KVO + 自动标志），接管时记日记「软件内核小窗桥已接管控制器（possible=…）」供真机定位。系统内核接法复查无确定性断点（`PlaybackEngine.configureAudioSession()` 为 .playback/.moviePlayback + setActive、Info.plist `UIBackgroundModes = audio`、`engine.player` 单一稳定实例均在），其自动小窗问题归第 3 项。
2. **控件消失得太快**（已修）：时长原为对齐 Flutter 横屏页 `_scheduleHide` 的 3 秒，与老版一致；真机仍嫌快的剩余来源是老版有、原生漏掉的两条行为——① Flutter 的 `_pinned` 含 `_dragging`（拖进度条/手势拖动中不隐藏），原生旧守门无 scrub 项，慢拖滑杆超过 3 秒控件会在手下消失；② Flutter 控件区任意 pointer down 都重置计时，原生只在「动作完成」后重置，点开倍速/清晰度菜单慢慢挑时计时照走。改：隐藏守门补 `scrubValue == nil && dragKind == .none`（不过时顺延重试）；chrome 控件层加 `.simultaneousGesture(TapGesture)`，任意点按即 `showControls()` 重新计时。另按用户拍板，隐藏时长 3 秒 → **5 秒**（`scheduleControlsHide`）。剩余差距：系统 Menu 打开后无状态可读，浏览菜单超过 5 秒仍可能隐藏（Flutter 自绘面板有守门，原生系统菜单无此信号）。
3. **划到后台不自动变小窗**（已修，待真机验）：三处断点——① 系统内核控制器从未设置 `canStartPictureInPictureAutomaticallyFromInline`，旧版只靠 scenePhase 到 `.background` 后手动 start，App 已挂起、调用常落空（本轮保留作兜底并注明主次）；② 软件内核该标志由 KSPlayerLayer 在它自己的 readyToPlay 里按 KSOptions 默认值（true）设置，不受本 App「自动画中画」设置管辖（关了也可能自动进），且设在可能已被替换的旧控制器上；③ 整条链依赖第 1 项的 isPossible 先成立。改：双桥统一新增 `autoStartEnabled`，由播放页按 `settings.autoPictureInPicture` 同步（进入播放页时 + 设置变化时），系统桥在 attach 与 didSet 时落到控制器，软件桥在每次重新接管时落，coordinator 状态回调里 `refreshAutoStart()` 把 KSPlayer 刚按其默认值动过的标志以本 App 设置为准覆盖回去。PiP 不可用时不进小窗、靠音频后台模式续声，降级安全（KSPlayer 切后台的 `enterBackground()` 本就是 no-op，不存在被内核暂停的断点）。另按用户拍板：**「自动画中画」默认改开**——`Stores.swift` 缺省由 `dictBool`（缺失=false）改为键缺失时取 true，已存过设置的用户不受影响。此前默认关与 Flutter 一致（老版 `playback_preferences.dart` 同为默认 false），从没开过的用户切后台不进小窗本是设置使然；本轮起新装/未存设置者默认开。
4. **切换横屏后控件消失**（已修）：播放页原本没有任何尺寸/方向变化处理——隐藏计时从最后一次点按起算、旋转不重置也不显形，竖屏点亮控件后转横屏（约 1 秒），计时在横屏落位后随即到期，控件刚到横屏就消失；chrome 布局本身按 GeometryReader 尺寸算，无 frame/safe area 异常。改：播放页 ZStack 加一层尺寸观察（GeometryReader + `onChange(of: proxy.size)`），尺寸一变即 `showControls()` 显形并重新计时，该层 `allowsHitTesting(false)` 不吃手势。

待真机验清单：① 加密流（软件内核）点小窗按钮进小窗、恢复全屏，日记应出现「软件内核小窗桥已接管控制器」；切集/切码率后小窗仍可用；② 双内核切后台自动进小窗（新装默认已开；老用户先确认「我的」页自动画中画开关状态）；③ 慢拖进度条超过 5 秒控件不消失、点开菜单慢挑不消失、无操作约 5 秒后才隐藏；④ 竖屏点亮控件后转横屏，控件应在场并重新计时；⑤ 非加密流（系统内核）小窗单独验一次（本轮系统内核只补自动标志，其手动小窗为真机首验）。

## 修复轮 13＋云盘修复（2026-11-28）：画中画重构 + 移动云盘黑屏闭环（1.7 build 1）

版本口径：本轮起版本号迭代为 **1.7**、build 重置为 **1**。来源：用户 2026-11-28 实测 1.6 后报三缺陷——播放页无小窗按钮、切后台不自动小窗、移动云盘点视频黑屏且界面无响应。逐项状态如下（「已修」只代表代码侧改完，真机结论以用户复测为准）：

### 画中画（轮 13）

1. **播放页无小窗按钮 + 自动小窗不打开**（已修，待真机验）：主因——软件内核的那只 PiP 控制器「出生太早」且终生不换。KSMEPlayer 的 `_pipController` 是 lazy var，首次访问时以当时的 `videoOutput.displayLayer` 建 ContentSource、之后不再自建；App 侧 coordinator 在 `makeUIView` 阶段（MetalPlayView 尚未入窗）就首访它，控制器绑死在未入窗的 displayLayer 上；轮 12 的 `refreshController()` 只在身份变化时重新接管，身份不变就永远是这只。跨集也不换：KSPlayerLayer `set(url:)` 走 `player.replace(url:)`，KSMEPlayer 与 videoOutput 全程复用，displayView 只在格式描述真变化时才换（用户固定 720p 变体整场不触发）。于是 `isPictureInPicturePossible` 终生停在 false——按钮以 possible 为显隐条件、切后台兜底也以 possible 为门槛，两症状同源。对照：能在 iOS 上跑通的 sample-buffer PiP demo 都是视图入窗后才建控制器；KSPlayer 自家 UI 的小窗按钮常显、直接 toggle，根本不读 possible。其余前提逐项核过均无断点：音频会话 `.playback/.moviePlayback`＋激活、`UIBackgroundModes = audio`、8-bit 内容帧确实进 displayLayer、回放委托四方法齐全且返回值有效。
   改（`SoftwarePlayerView.swift`）：桥**不再借用** KSMEPlayer 的 `pipController`——新增 `sourceProvider`（coordinator 注入，返回当前 displayLayer + 内核本体；渲染视图未上屏时返回 nil），桥在图层入窗后用 `AVPictureInPictureController.ContentSource` **自建**控制器；`refreshController()` 在入窗回调、状态/进度回调里高频核对，图层被换就按新图层重建（小窗进行中不重建）。新增 `SoftwarePiPPlaybackDelegateProxy`：ContentSource 的回放委托经它转发回 KSMEPlayer 本体的 public 实现。KVO 改 `[.initial, .new]`；possible 每次变化记日记（带图层状态 rawValue），自建时刻记 supported/possible/图层状态/时长，WillStart/DidStart/DidStop/启动/停止请求全记，`failedToStart` 带 NSError domain+code。`start(manual:)` 在 possible 为 false 时也照样调系统启动（防 KVO 滞后），1.2 秒看门狗兜底——手动启动失败/无响应经 `onFailed` 给页面 toast（「小窗暂不可用」/「小窗启动失败，请重试」），后台自动兜底（manual=false）失败只记日记。
2. **小窗按钮改常显**（已修，待真机验）：`PlayerView.swift` 顶栏、竖屏集数条、横屏工具栏三处去掉 `if pipPossibleNow` 门控，未就绪时半透明（opacity 0.45）提示状态；设置面板「小窗播放」行去掉 `.disabled(!pipPossible)`。理由：KSPlayer 自家 UI 即常显直调；老 Flutter 版虽也以 possible 门控，但它走 AVPlayer 通路、possible 可靠，与本链路不可比；常显+点击必反馈是唯一能终结「控件没有」的方案。scenePhase 切后台兜底同步去掉 possible 门槛，改走桥的 `start(manual: false)` 静默启动。系统内核 `PiPBridge` 同口径补强：KVO `[.initial, .new]`、possible 变化/接管/WillStart/DidStart/DidStop/启动请求日记、failedToStart 回调（带 domain/code）、看门狗 + onFailed；页面 `start()` 已给两个桥都接上 onFailed → toast。
3. **自动画中画默认开的一次性迁移**（已修，待真机验）：轮 12 的「默认改开」只改键缺失时的缺省，从 1.5 覆盖安装、已存 `autoPictureInPicture=false` 的用户不生效（用户本人即中招，且桥每次状态回调按设置把自动标志刷成 false，与 possible 无关）。改（`Data/Stores.swift`，落点 `SettingsStore.init`）：`settings.json` 中新键 `autoPipDefaultV2Applied` **缺失**时触发——`autoPictureInPicture` 强制置 true、标记置 true、init 末尾立即 `save()` 落盘（值+标记同写）；标记存在后完全按用户存的值读，用户之后在「我的」页关掉即以用户为准、永不再强制。新装用户同样走一次（值本就是 true，无副作用）。
4. **两条同症状死路如实记录（本轮未根治）**：① 10-bit 软件解码内容——帧被包成 `PixelBuffer`，其 `cvPixelBuffer` 恒为 nil，MetalPlayView 只走 Metal 通路、displayLayer 一帧都收不到，possible 必 false；与内容格式绑定（不是用户本次报的 720p H.264），根治需 KSPlayer 改帧通路，超出本轮范围，本轮日记（图层状态）可把它与主因区分开。② 设备级开关——iOS 设置→通用→画中画被关时 possible 也恒 false，代码侧无法区分，本轮的「点按钮必有反馈 + 失败日记带错误域/码」即为它留的判别口。

### 移动云盘黑屏＋卡死（云盘修复）

链路复核：点击路由存在（`FileBrowserView.swift` 视频行 → `play(entry)` → `client.target(entry)` → 成功才组 PlaybackRequest 并 fullScreenCover 呈现 PlayerPage；取链失败只在浏览页出 notice，不会进黑屏）；取链与老版 Dart `file_sources.dart` 逐项对照无差异（cdnSwitch 真用 cdnUrl、否则 url、两边都不带 headers），`jsonRequest` 全异步、25 秒超时，无同步阻塞、无无限重试——**用户能进黑屏，说明取链成功，断点全在播放层的失败闭环**。全仓扫过同步阻塞原语（文件/播放路径无 semaphore/同步网络/主线程 sleep），「卡死」不是主线程冻住，而是下列断点 1 的无限恢复循环＋断点 3 的资源耗尽＋断点 4 的无出口三者叠加。1.5 审计只核对了「链路环节在不在」，没有追失败闭环的计数器复位条件——清零点藏在 readyToPlay 回调里，从链路图上看不见，这是审计与实测的出入所在。

1. **断点 1（主因）：恢复预算被「打开成功」无条件清零，失败闭环可无限循环**（已修，待真机验）：`installItem` 的 `.readyToPlay` 回调无条件把 recoveryAttempts/recoveryRefreshes/formatFailureRetries 清零，而 `AVPlayerItemFailedToPlayToEndTime` 通知又调 handleFailure 进恢复阶梯——「地址能打开（ready）却撑不住播放」的流形成死循环：ready → 播不动/失败 → 恢复第 1 次（重取址）→ ready → 预算又清零 → ……phase 在 loading/ready（黑屏）之间反复，**永远到不了带「返回」的失败页**；位置卡死看门狗（tick，20 秒）同理被反复重置。改（`PlaybackEngine.swift`）：删去 readyToPlay 处的四项无条件清零；预算清零改到新增的 `recordChainSuccessIfNeeded`——与「播成功」同一口径（位置越过起始点 1 秒；软件内核另需首帧＋上屏证据）才清 recoveryAttempts/recoveryRefreshes/formatFailureRetries/chainFormatFatal。能开不能播不再重置阶梯，循环必然终止到失败页。
2. **断点 2：普通打开失败永远不给软件内核机会**（已修，待真机验）：系统内核打开失败时，原先只有「格式致命」或探针判定容器不支持才换软件内核，其余失败一律在系统内核上刷 6 次恢复后直接失败；老版 Flutter 播云盘文件靠的是 FFmpeg 系播放器，原生对应的软件内核对非格式类失败从不被调用。改：`handleFailure` 耗尽分支落失败页前，若当前是系统内核、软件内核本链还没试过、有 URL、非本地文件 → 先换软件内核同计划再试一次，双内核都败才 failNow（与软件侧既有闭环口径一致）；`scheduleRecovery` 取址拿不到且预算已满的末支由直接 failNow 改回 handleFailure 走耗尽分支，不绕过换内核机会。
3. **断点 3：MP4 结构探针无字节上限 + 从不取消，可整文件灌入内存**（已修，待真机验）：`MP4StructureProbe` 的 didReceive 只 append、无上限、不中途取消——服务器无视 Range 回 200 全量时要把整个文件收进内存才收尾（云盘文件动辄数百 MB–GB，内存暴涨且带宽被探针与播放器互抢）；审计探针自持、无人登记取消，每次 load/恢复重开都新挂一轮，与断点 1 的循环叠加就是多轮全文件下载并发。改：探针加每步字节上限（盒头步 8MB、moov 步 moovFetchCap+256KB），didReceive 到顶即 cancel 并在 didComplete 按已到数据收尾（200 全量转本地步进解析、moov 步快速收尾）；新增 `cancel()`，fetch() 加 `guard !finished` 防取消后又起下载；新增 `auditProbes` 数组登记审计探针、全部完成时清空，`load()` 开头统一 cancel 上一轮探针。
4. **断点 4：加载遮罩没有任何出口**（已修，待真机验）：PlayerPage 经 fullScreenCover 呈现（无手势退出），加载态遮罩原先只有转圈和文案、**没有返回按钮**，失败页虽有「返回」但断点 1 让失败页永不出现，用户唯一的出口是控件层里会随 ready 阶段自动隐藏的返回钮，实际体验就是困死在黑屏里。改（`PlayerView.swift`，与轮 13 改动区域不重叠）：加载遮罩加常驻「返回」按钮，动作与失败页一致（saveProgressNow → engine.pause → dismiss），加载多久都能退出。

夸克顺带核过：路由与透传完整（`QuarkSourceClient.target` 取 download_url 并带 Cookie/Referer/桌面 UA 三件套 → PlaybackRequest.headers → 资源代理逐请求注入，私有失败还有直连带头兜底），代码上未见夸克特有断点；本轮引擎层三修（预算、换内核、探针）对夸克同样生效。

待真机验清单：① 播软件内核片（CENC），「我的→诊断」应依次出现「软件内核小窗桥已自建控制器（supported=true possible=… 图层状态 …）」「小窗系统已开始查询回放状态」「软件内核小窗 possible 变为 true」，三条齐 = 小窗主因修复成立；② 播放页顶栏/工具栏应始终有小窗按钮（未就绪时半透明），点它应进小窗；若点后 toast「小窗暂不可用」且日记有「启动 1.2 秒无响应」或「启动失败（domain code）」，把该行原文发回判别路径（图层状态 failed/unknown 且内容 10-bit = 死路 ①；supported=false 或失败码指向系统禁用 = 死路 ②，查手机设置→通用→画中画）；③ 老用户升级后首次启动起「自动画中画」应为开，播放中划后台应自动进小窗，日记应有「启动请求（manual=false …）」或系统自动链路的即将开始/已开始；④ 切一集、切清晰度后重复 ①②（验证图层更换后的重建）；⑤ 系统内核片源重复 ②③；⑥ 移动云盘点开一个视频：能播即通；若仍不能播，应等到失败页出现（不再无限黑屏），把失败页文案＋诊断里本次播放的完整段落（播放计划→探针→路由→失败行）抄回即可定位；⑦ 加载超过十几秒时点遮罩上的「返回」，应能正常退回文件列表；⑧ 顺带点一个夸克网盘视频，确认同样能播/能到失败页。

## 修复轮 14（2026-11-28）：全面自查加固轮（1.8 build 1）

版本口径：本轮起版本号迭代为 **1.8**、build 重置为 **1**。来源：2026-11-28 凌晨对原生版做的全面只读自查（五路并行审计）问题清单，本轮取高优先 6 项落地：H1（删数据丢用户文件）、H6/H7（串集与软件内核永久黑屏）、H8/H9（FTP 无限转圈/挂起）、M26/M27/M32（数据静默丢失三件套）、下载侧 CENC 静默产出不可播文件。逐项状态如下（「已修」只代表代码侧改完，真机结论以用户复测为准）：

1. **H1：「删除全部数据」会删光用户自选下载文件夹里的全部内容**（已修，待真机验）：自定义下载位置时 `downloadsDirectory = <用户文件夹>/downloads`，旧调用方传给删除逻辑的是它的父目录——就是用户文件夹本身；`deleteAllData` 把该根下每个条目逐个删除，用户放在该文件夹里的无关文件会被永久删光，远超确认弹窗文案范围。改（`Views/SettingsGroupViews.swift`）：删除根按位置分口径——内置位置保持原口径（downloads 的父目录是 App 专属目录：support 即数据目录本身、documents 即 Documents/LvguoNative）；自定义位置只传 downloads 子目录本身，只清它自己的内容，绝不向上删父目录。`deleteAllData` 同步写明契约注释：downloadsBase 的内容会被逐项删除，调用方必须保证它是 App 专属目录。
2. **H6：恢复/重试任务无代次校验，会把用户已切走的集顶掉**（已修，待真机验）：`scheduleRecovery` 与 `retryFromUI` 起的 Task 原先不捕获 `loadGeneration`、句柄不存不可取消，退避（0.8–6 秒）或取址期间用户切到另一集，旧任务醒来无条件 `load(fresh)` 把正在看的新集顶掉（串集）；且 `load()` 从不复位 `recovering`，新集失败会被 `guard !recovering` 静默挡住无反应。改（`Player/PlaybackEngine.swift`）：两处 Task 各捕获发起时的 `loadGeneration`，退避醒来与取址回来后各校验一次、代次已变直接收手；句柄存为 `recoveryTask`/`retryTask`，`load()` 开头统一 cancel 并置 nil，同时复位 `recovering`。
3. **H7：软件内核 ready 后没有独立看门狗，挂死即永久黑屏**（已修，待真机验）：旧的 20 秒卡死判定写在 `noteSoftwareProgress` 内部，依附于「还有进度回调」；KSPlayer 就绪后挂死、不再回调进度时永远触发不了，30 秒加载看门狗又只管 `.loading` 阶段——ready 后挂死就是无限黑屏、不到失败页。改（`Player/PlaybackEngine.swift`）：新增 `armSoftwareStallWatchdog`——每 5 秒自查一轮、与任何进度回调无关：意图播放（`intentToPlay`）、phase 已 ready、位置 20 秒没推进 → 走既有 `softwareKernelFailed` 失败路径进恢复闭环。用户主动暂停不触发（`intentToPlay = false` 时跳过，且 `play()` 恢复时刷新停滞计时基线，长暂停后恢复不误判）；切集/重开（代次变化）或切走软件内核时看门狗自停；触发前先刷新计时防连环触发。
4. **H8/H9：FTP 建连与数据读取无超时，服务器异常时无限转圈/永久挂起**（已修，待真机验）：`FtpLineChannel.start()` 原先只在 NWConnection 进入 `.ready/.failed/.cancelled` 时才 resume，`.waiting`（防火墙丢包、主机不存在、IP 写错）永不落定 → 浏览页全屏转圈只能杀 App；数据连接的 `readAllData()`/`streamData()` 无 deadline（控制通道 `nextLine` 本有 25 秒超时），服务器半开时列目录/下载永久卡住无报错。改（`Files/FtpClient.swift`）：建连加 20 秒看门狗（`connectTimeout`，超时 cancel 并抛「连接超时」）；数据读取加 25 秒空闲超时（`dataIdleTimeout`，与控制通道同口径，超时整连接作废抛错）。
5. **M26：原生 JSON 存储无 .bak 容错，文件一损坏下次保存即全量清空**（已修，待真机验）：旧 Flutter 版有 `<name>.bak` 兜底，原生 `readJSON` 失败返回 nil 后各 Store 把 nil 当空数据，之后任意一次 save 就用空/默认内容原子覆盖坏文件——历史（上限 300 条）/设置/下载记录整表静默归零无提示。改（`Data/Stores.swift`）：`writeJSON` 覆盖前把现有文件复制一份 `<name>.bak`；`readJSON` 主文件缺失/解析失败时回落读 `.bak`，不再直接归零。
6. **M27/M32：迁移被一颗坏模块堵死、存储文件损坏被按成功结案且原因永远看不到**（已修，待真机验）：旧实现里模块迁移循环内任一 `copyItem` 抛错整轮中断，每轮启动在同一坏模块重撞、其后的模块永远搬不过来；错误只进 `report.errors`，而 `Report.summary` 不含 errors，诊断页/「我的」页/日记都只显示 summary，失败原因全仓无展示出口；旧历史/设置文件主文件与 .bak 都损坏时 `readStoreFile` 返回 nil 被直接跳过、迁移标记照常落盘永久结案，用户以为数据丢了且永不重试。改（`Data/Migration.swift`）：模块迁移改逐个 do/catch——单个失败记进 errors 并继续搬后面的；存储文件「源文件存在但解析失败」记 error 且**不写迁移标记**，下次启动还会重试；`Report.summary` 带上错误条数与首条错误，诊断页能直接看到。
7. **下载侧 CENC：任务正常走完却产出播不了的加密文件且全程无提示**（已修，待真机验）：下载链全程丢弃变体的 `decryptionKeyHex`，带钥的 CENC 变体下载完标「已下载」，用户点播才发现播不了，界面/日记/任务 note 均无任何说明（下载侧解密本身仍未接，属已知差距）。改（`Data/Downloads.swift`）：入队选变体时若所选变体带 `decryptionKeyHex`，直接拒绝入队并抛明确提示「加密内容暂不支持下载」，不再静默产出不可播文件。

待真机验清单：① 下载位置设为自定义文件夹（里面放几个自己的文件）→「删除全部数据」后，那几个文件应完好、只清了 downloads 子目录与 App 数据；② 某集播放失败进入恢复等待时立刻切到另一集，新集不应被旧集顶掉，新集自身失败时应有正常失败反应；③ 软件内核播放中人为断网/拔流后，ready 后约 20 秒无推进应进失败/恢复流程而非永久黑屏；暂停超过 20 秒再恢复不应被误判卡死；④ FTP 填一个不存在的服务器地址打开，应在约 20 秒内报「连接超时」而非无限转圈；⑤ 正常使用后查数据目录，history/settings 等 JSON 旁应出现同名 `.bak`；⑥ 详情页对带 CENC 密钥的变体点下载，应直接提示「加密内容暂不支持下载」且不产生下载任务。

## 修复轮 15（2026-12-01）：1.9 全面优化轮——界面统一 + 装包健壮性 + 返回闪退 + 控件一闪而过（1.9 build 1）

版本口径：本轮起版本号迭代为 **1.9**、build 重置为 **1**。来源：2026-12-01 五维全量审计（UI 一致性/玻璃一致性/健壮性/缺失功能/流畅度与过渡）+ 返回闪退与控件一闪而过的专项定位。本轮取审计建议的当轮集 9 组 + 闪退定位 4 条 + 控件定位 3 条落地。逐项状态如下（「已修」只代表代码侧改完，真机结论以用户复测为准；本机无 Xcode，本轮改动未本地编译验证，靠 CI 构建验证）：

1. **UI-1：五个 Tab 根页系统大标题收起**（已修，待真机验）：旧版每页内容起点约屏幕高度 21%（搜索行 + 大标题行约 120pt），黑底下更显空（用户 2026-11-30 真机截图反馈）。改：首页（`Views/HomeView.swift`）隐藏系统导航栏、自绘紧凑头（「首页」title2 粗体与搜索圆钮/封面虚化圆钮同一行，玻璃圆钮沿用详情页 `roundGlassButton` 范式，站源模式才出现）；其余四页（资源/下载/历史/我的）统一 `.inline` 小标题。
2. **H2＋N1：模块调用无超时兜底、Task 取消不传播**（已修，待真机验）：`ModuleRuntimePool.call` 旧版对模块 JS 的 `evaluateScript` 无超时——模块死循环/回调永不返回时转圈永不结束、只能杀 App，且页面 Task 取消对已发出的调用无作用。改（`Modules/ModuleRunner.swift`）：调用与 60 秒计时/调用方取消三方竞速，超时或取消即把该运行时**退役**（不回空闲池、计数减一并唤醒排队者建新实例接替，杜绝把卡死上下文借给下一个调用），超时抛「模块响应超时，请重试」并落一条日记；排队等待同样带 60 秒超时与取消摘除。说明：JSContext 无公开脚本中断 API，真正卡在 JS 死循环里的那一拍无法强杀（运行时被隔离退役，不再影响后续调用），此限制与对齐表「调用超时中断」行口径一致。
3. **H3/H4/H5：装包健壮性**（已修，待真机验）：改（`Modules/ZipReader.swift`、`Modules/ModuleStore.swift`）：zip 条目数上限 1024（中央目录解析阶段拦截）；解压按条目声明的未压缩大小先行拦截、inflate 输出上限在解压循环内强制（声明大小可伪造），消除 deflate 炸弹的整包驻留；URL 装包改流式下载（`PackageDownloader`），边下边计数、超 8MB 立即取消抛错，不再整包读进内存后才查上限。
4. **F1：自建封面加载器**（已修，待真机验）：新 `Views/CoverLoader.swift`——`CoverImageCache`（NSCache 300 条/64MB + ImageIO 降采样到显示尺寸 + 后台队列解码）与 `CoverImageView`（内存命中直出、网络加载 0.25 秒淡入、占位 photo 图标、任务随 URL 变化取消）；替换首页格子/历史海报/详情头部/搜索结果四处系统 AsyncImage（AsyncImage 无内存缓存、无降采样，是滚动卡顿的最大单一来源）；分页加载后对下一页封面预取；「清理缓存」动作同步清封面缓存（`StorageService.clearCache`）。
5. **G1/G2/G3：玻璃一致性**（已修，待真机验）：非播放器三处 sheet（资源页添加模块、设置页代理地址、弹幕屏蔽词）去掉 `.presentationBackground(.ultraThinMaterial)` 旧材质，回落系统默认呈现（iOS 26 原生玻璃）；详情页底部双胶囊并入 `GlassEffectContainer` 成组（同组玻璃融合借形）；历史页来源标签由扁平绿填充改玻璃胶囊。**例外（待真机对比）**：播放器内两处 sheet（`PlayerView` 播放设置面板、选集面板）覆在视频画面上，旧材质可能承担文字可读性，本轮保留 `.ultraThinMaterial` 不动，待真机对比可读性后再定去留。
6. **UI-2/UI-3：空状态与格子标题统一**（已修，待真机验）：首页（无模块/无文件源/分类为空）、搜索（无结果）改系统 `ContentUnavailableView`，与文件源空态、收藏页同口径；首页与搜索的格子标题改 `lineLimit(2, reservesSpace: true)` 预留两行行高，短标题不再把下一行封面顶得上下参差。
7. **F3/F4：低风险动画与分页提前量**（已修，待真机验）：首页格子集合按 id 集合变化补 0.2 秒 easeInOut（进度类高频变化不挂动画，防闪烁）；历史来源筛选、下载列表条目增减同口径补动画；首页/搜索分页触发点提前（滚到距尾 6 个条目即拉下一页），消除滚到底才转圈的顿感。
8. **N2：网盘地址强解包**（已修）：`QuarkSourceClient.apiURL` 的 `components.url!` 改抛 `FileSourceFailure`（`Files/CloudClients.swift`），畸形 base 串不再直接闪退。
9. **返回闪退（专项定位 4 条）**（已修，待真机验）：① 软件内核小窗中退出：延迟拆除的 handler 旧版弱捕获 coordinator 且无人强持有，dismantle 后即被释放、拆除永不执行、KSPlayerLayer 走 deinit 裸释放 FFmpeg——改小窗桥 `deferredTeardownOwner` 强持有到拆除执行完，延迟期间先摘小窗源并以 `deferredTeardown` 标志断开 delegate 回写（`Player/SoftwarePlayerView.swift`）。② 普通退出双重拆除：`teardownNow` 旧版同调用栈同步 `stop()` 后立即置 nil——改单次化两拍拆除（先置 `tornDown` 断回写、渲染视图脱挂，下一 runloop 才 stop、再下一拍才置 nil）。③ 系统内核退出无编排：`PlayerLayerView` 补 `dismantleUIView`（先桥 `teardown()` 清 delegate/控制器——小窗进行中跳过，再摘图层 player），引擎补显式 `shutdown()`（停播、卸条目、失效三路 KVO、关停资源代理），非小窗路径由 `PlayerPage.onDisappear` 调用（`Player/PlayerView.swift`、`Player/PlaybackEngine.swift`）。④ 资源代理泄漏：`PlaybackResourceLoader` 旧版无 deinit、会话从不失效（会话强持有 delegate，一进一出播一集漏一份）——补 `shutdown()`/`deinit`：失效会话、结清在途加载请求、关停后回调一律拒绝并 finish。
10. **控件一闪而过（专项定位 3 条）**（已修，待真机验）：① 隐藏守门漏 Menu——倍速/清晰度/画面比例/定时菜单展开不置任何标志，5 秒到点整层连菜单一起拆除；改五处 Menu 的 label 点按经 simultaneousGesture 置 `controlsMenuOpen` 守门标志（选项 action 都走 showControls 清标志，点外部关闭有 30 秒兜底清标志）。② 隐藏判据改统一口径「距最后一次控件层交互 ≥ 5 秒」：新增 `lastControlsInteraction` 时间戳 + 隐藏计时代次校验（迟到的旧计时凭代次作废，根除孤儿计时），交互不足 5 秒时按剩余时间顺延；`isPlaying` 翻转只记时间戳、不再整表重排计时。③ 单击 toggle 加代次校验：双击到达推高代次后，已排的单击动作执行前自检作废，不再只靠 cancel 时序。

待真机验清单：① 首页内容起点明显上移、四页小标题生效；② 构造慢模块/断网时模块调用应在 60 秒内报错而非无限转圈，报错后其他模块调用正常；③ 播放中打开倍速/清晰度菜单停留超过 5 秒，菜单不应被控件隐藏带走；④ 双击快进后控件不应被残留的单击动作误关/误开；⑤ 软件内核小窗播放中返回，关小窗后应无闪退、无残留声音；⑥ 系统内核普通返回与软件内核普通返回各重复数次，无闪退；⑦ 滚动首页/历史长列表，封面应先占位后淡入、二刷秒出；⑧ 详情页底部双胶囊玻璃成组观感、历史页来源标签玻璃观感；⑨ 播放设置/选集两面板在视频上的可读性（决定 G1 例外去留）。

## 修复轮 16（2026-12-01）：1.9 真机验收三项未过修复——控件点出来就没 / 小窗点了没反应 / 移动云盘白屏（1.10 build 1）

版本口径：本轮起版本号迭代为 **1.10**、build 重置为 **1**。来源：1.9 真机验收（用户 2026-12-01 回：返回不闪退 ✓、首页上移 ✓；控件仍消失 ✗、小窗仍不好用 ✗、移动云盘仍播不了 ✗），并经用户补充细节（控件「点出来就没，返回都点不到」；小窗「点小窗没反应，不自动进小窗」；移动云盘「直接白屏」）。本轮只修这三项，逐项状态如下（「已修」只代表代码侧改完，真机结论以用户复测为准；本机无 Xcode，本轮改动未本地编译验证，靠 CI 构建验证）：

1. **控件点出来就没、返回点不到**（已修，待真机验）：时序走读结论——轮 15 只给单击 toggle 加了代次校验，**0.3 秒延迟本身没去掉**（与轮 15 自己的「单击即时化」口径不符）：第一下点按后 0.3 秒内毫无反馈，用户连点第二下，第一下的排队 toggle 刚把控件点出来，第二下的排队 toggle 随即又把它关掉，净可见约 0.3 秒；瞄准返回的那一下也常落在控件尚未进视图树的窗口里，被手势层当成又一次 toggle 吃掉。改（`Player/PlayerView.swift`）：① 单击改**即时 toggle**，删掉 tapWork 延迟与 tapGeneration；双击的第二拍靠时间窗识别（与上一拍 < 0.4 秒视为同一序列）：第二拍不 toggle、只把显隐恢复到序列开始前（`controlsVisibleBeforeTapSequence`），双击回调先行时凭 `lastDoubleTapAt` 让第二拍的单击跳过——两种到达顺序都收敛到「双击不改变显隐」，双击快进/播停动作照常。② 新增 `controlsShownAt`（只在 showControls 唤出瞬间写）作为隐藏计时的唯一可信起点：hideWork 到点先复查——控件已隐藏直接退出不再顺延；距唤出不足 5 秒绝不隐藏、按剩余时间顺延（此前时钟 `lastControlsInteraction` 还会被引擎 isPlaying 翻转等非用户路径改写）。返回按钮与控件同层（chrome 在手势层之上）的既有结构不变，控件稳停后返回可点。
2. **小窗点了没反应、不自动进小窗**（已修，待真机验）：根因在系统内核侧——带请求头/播放列表的计划经资源代理打开，资源 URL 是自定义 scheme `lvguo-media`（`Player/PlaybackEngine.swift` 的 `PlaybackResourceLoader.scheme`），**这类条目系统小窗恒不可用**（isPictureInPicturePossible 永不为真）：手动 start 是静默空转（只有 1.2 秒后一条一闪而过的 toast），自动小窗（canStartPictureInPictureAutomaticallyFromInline）永不触发——而站源内容几乎都带请求头，等于系统内核的小窗对主力内容全灭。音频会话（.playback/.moviePlayback）、后台 audio 模式、自动画中画默认开与迁移、控制器在 makeUIView 提前创建，均核查无误。软件内核侧核查：KSOptions 的 `isUseDisplayLayer()` 默认成立（display 默认 .plane，本 App 从不改），displayLayer 帧通路前提在；桥的自建控制器/看门狗/toast 链完整。改：① 引擎新增小窗直连条目切换（`PlaybackEngine.swift`）：带头**直链文件**计划（非播放列表文本）改用带头直连条目（AVURLAssetHTTPHeaderFieldsKey，与既有直连兜底同一机制）后小窗才成为可能——自动画中画开启时在首个条目就绪后静默切换一次（保留播放位置与意图）；手动点小窗时按需切换、直连条目就绪后经 `PiPBridge.pipDirectAssetReady` 与 possible 的 KVO 两路汇合补启动；切换失败（直连打不开）回代理条目继续播、小窗让位给播放且本链不再重试。② `PiPBridge`（`Player/PlayerView.swift`）新增 `startWithAssetPreparation`（等 possible 补启动 + 3 秒看门狗），`PlayerPage.startPiP` 按 possible/可否切直连分发，点小窗必有确定结果（进小窗或 toast 说明）。③ 两桥启动看门狗 1.2 秒放宽到 2.5 秒（采样缓冲小窗的系统评估可能超过 1.2 秒，旧值会在其实正在启动时抢先弹「暂不可用」）。播放列表文本类计划仍走代理、小窗仍不可用，此时点小窗由桥看门狗给「小窗暂不可用」toast，不再无声。轮 15 的 B1 小窗拆除强持有逻辑未动，进过小窗再返回的拆除路径保持原修法。
3. **移动云盘点视频直接白屏**（已修，待真机验）：全链走读结论——取链/列目录与 Flutter 原版 Dart 逐项一致（路由查询、calSign 签名、/file/list 的 parentFileId 根为 "/"、/file/getDownloadUrl 的 cdnSwitch/cdnUrl/url 取法、失败抛 FileSourceFailure 带原文），取链失败在列表页有 notice、列表失败有错误页、播放引擎侧所有失败都落深色失败页带文案，**播放链上没有静默吞错的环节**；能确证的空白点在浏览页呈现层：① 加载态只有一只转圈浮在默认浅色背景上、无文案、无总超时——移动云盘列目录是「路由查询 + 分页多请求」串行，单请求 25 秒级超时叠加后整体无上限，慢响应时页面长时间停在该状态，真机观感即白屏；② `Group` 在 entries 与 errorText 都为空且不在加载中时渲染为空（整页空白无出口）；③ 点播取链等待期界面零反馈、失败只在列表顶留一行小字；④ 播放盖内容 `if let playRequest` 无 else，地址没准备好时会开成空白盖。改（`Files/FileBrowserView.swift`、`Files/FileClients.swift`、`Views/HistoryView.swift`）：加载态加「正在打开「源名」」文案；`load()` 加 30 秒总超时（到点取消列表任务、落带原因的错误态可重试；`FileNetwork` 同步把任务取消从「连不上服务器」里拆出来、原样透出 CancellationError 供上层区分超时）；Group 补兜底错误分支；`play()` 点按即在列表顶显示「正在打开《文件名》，现取播放地址…」、取链中禁重复点按、失败文案带原因并记日记、地址非法单独记日记；三处播放盖（浏览页、HTTP 直链页、历史续播）内容补 else 错误页（带关闭出口）。取链接口本身按代码可验证事实未动（未臆造返回结构）。

待真机验清单：① 播放中点一下屏幕唤出控件：控件应立即出现并停留 ≥ 5 秒，期间点返回能正常退出；操作控件（拖进度、开倍速/清晰度菜单慢慢挑）过程中控件不消失；连点两下屏幕（双击快进/播停）后控件显隐与点按前一致、不闪没。② 系统内核内容（带请求头的站源视频）点小窗按钮：应能进小窗（首次点按会先静默换直连条目、稍等片刻自动进窗），或给出明确 toast 说明；播放中切后台应自动进小窗。软件内核内容同样验一遍按钮与切后台。③ 移动云盘：打开源后列表在合理时间内出现（慢网络最长约 30 秒落到带原因的错误页、可重试），绝不长时间白屏；点视频后列表顶有「正在打开」提示，随后能播起来，或给出带原因的明确报错，绝不白屏。

## 修复轮 17（2026-12-01）：2.0.0 真机两项未过修复 + 首页冷启动加速 + 红果式推荐流（2.0.1 build 11）

版本口径：本轮起版本号迭代为 **2.0.1**、build **11**。来源：2.0.0 真机验收（控件仍一闪而过 ✗、小窗仍根本用不了 ✗）+ 专项诊断报告 `pip-controls-diagnosis-2.0.0.md`（根因均已代码层定案）+ 用户新增反馈（初次打开应用反应非常慢、老是加载；站源推荐能不能用红果那种直接显示播放）。用户拍板：修复轮 17 与推荐流全部做完一起推。逐项状态如下（「已修」只代表代码侧改完，真机结论以用户复测为准；本机无 Xcode，本轮改动未本地编译验证，靠 CI 构建验证）：

1. **控件一闪而过**（已修，待真机验）：定案（诊断报告 §3.2）——轮 16 自己新增的双击序列快照恢复是元凶：唤出控件后 0.4 秒内的跟随点按（去点返回/小窗、没精确落在按钮上）被单击回调凭时间窗误判成「双击第二拍」，`restoreControlsVisibilityAfterDoubleTap` 直接把显隐恢复成唤出前的隐藏态，且完全绕过 `controlsShownAt` 的 5 秒守门。改（`Player/PlayerView.swift`）：① 删除快照恢复机制（`controlsVisibleBeforeTapSequence`、`restoreControlsVisibilityAfterDoubleTap` 与单击第二分支全删，`lastTapAt` 一并删除）；「恢复显隐」移进已被识别器确认的 `handleDoubleTap` 开头——第一拍单击 toggle 前记下显隐（`controlsVisibleBeforeDoubleTap`），双击确认后凭它撤销；`lastDoubleTapAt` 的跳过窗口收紧到 0.25 秒。② 纵深防御：新增 `hideControls()` 统一隐藏出口，最小驻留守门——距最近一次 `showControls` 不足 1 秒的隐藏一律忽略；单击 toggle 的隐藏走此出口（自动隐藏计时的 5 秒复查、锁定的直接置位不经此路，语义不变）。③ 顶栏返回/小窗/设置三钮命中域放大到 44×44（竖屏集数条小窗钮 44×44、横屏工具栏小窗钮宽 44），减少瞄按钮差几像素落进手势层的近失点按。
2. **软件内核小窗**（已修，待真机验）：① 帧供给通路显式钉死——拉取 KSPlayer 2.3.4 源码（tag tarball）核实：`isUseDisplayLayer` **不是可写属性**，是 `KSOptions` 的 open 方法，定义即 `display == .plane`（`KSOptions.swift:256-258`），`display` 默认 `.plane`（同文件 :77），`MetalPlayView` 只在此成立时把解码帧 enqueue 进 displayLayer。轮 16 README 的「默认成立」结论与源码一致，但本 App 从未显式设置过 `display`，全局默认一旦被改动通路会静默关闭；改 `SoftwarePlayerSurface.makeOptions`（`Player/SoftwarePlayerView.swift`）每请求显式置 `options.display = .plane`。② 桥 `start()` 防重建落空：旧版 start 第一行 `refreshController()` 若刚把控制器换成全新的，立即对其 `startPictureInPicture()` 注定落空；改为——图层未变走原立即启动（拆为 `startNow`）；控制器在本调用里被重建时只登记待启动，等新控制器 possible 的 KVO 翻真后补启（复用系统桥 pending 模式），6 秒未翻真按手动失败给 toast、不静默。控制器自建时刻的日记已含图层状态与时长，possible 变化日记含图层状态，下个真机回合可凭「图层状态/系统查询回放状态」两条日志定案帧通路。
3. **系统内核小窗**（已修，待真机验）：① 直连互换失败回退后不再永久放弃：`switchToDirectAssetForPiP`（`Player/PlaybackEngine.swift`）在手动请求入口先清 `pipSwapFellBack`/`pipDirectSwapDone` 再走一次切换（回退时已重装代理条目、`pipNeedsDirectAsset` 随之重新成立；再失败仍走原回退分支重新置位）。自动静默切换仍只试一次，不反复换条目打扰起播。② 手动互换等待看门狗（`PiPBridge.startWithAssetPreparation`）3 秒放宽到 6 秒；条目就绪回调 `pipDirectAssetReady` 与 possible 的 KVO 两路汇入 `startPendingIfNeeded` 补启的既有链路保留——慢 CDN 上 pending 不再被提前清掉。
4. **首页冷启动加速**（已修，待真机验）：① 落盘缓存秒显（新 `Views/StationFeed.swift` 的 `HomeCatalogCache`）：上次成功的首页载荷（分类 + 选中分类 + 第一页条目 + hasMore）按模块 id 存 App 数据目录，冷启动先渲染缓存、后台刷新替换；刷新失败且有缓存时静默保留缓存（只记日记），无缓存才走加载态。② 首页路径超时单独缩短：`ModuleRuntimePool.call` 与 `ModuleProvider.categories/catalogPage` 新增可选 `timeout` 参数（默认 nil、走全局 60 秒守门不动），首页 categories 与第一页 catalogPage 传 **20 秒**；模块池 4 实例并行口径不变。③ 加载态改骨架：无缓存时显示与真实网格同列宽的格子骨架（呼吸透明度），不再整屏只有一个转圈。文件源页未涉及。
5. **红果式推荐流**（新增，待真机验）：站源页默认改为竖滑推荐流（新 `Views/StationFeed.swift`），原网格保留、站源页头部下加「推荐流/网格」小切换（不持久化）。流本体：全屏条目上下滑动分页吸附，每条一部剧，滑到即自动播放——有观看历史的按详情页同规则定续播集与续播点、没有的播第 1 集；有声播放（不套全屏页的默认静音设置）；滑走暂停、滑回直接续放不重新解析；点条目以当前集/当前进度重新取址进现有全屏 `PlayerPage`（共用同一会话，进度/选集/弹幕注入接续），全屏返回后按历史对齐集数/进度续放。条目叠加：封面打底（解析中/失败占位）、底部渐变上的剧名、集数标签、简介一行、「点击全屏观看」提示；解析失败显示占位 + 点按重试，不自动跳条。数据 = 站源首页主推荐（第一个分类）列表、与网格同源同序、按 id 去重，滚近尾部（距尾 3 条）按页续拉；只预解析当前条，下一条只预取详情（`FeedDetailCache`）不解析媒体。播放复用：表面视图与全屏页同一套（系统内核 `PlayerLayerView` / 软件内核 `SoftwarePlayerSurface`，按引擎活动内核切换，画面填充为竖屏裁切铺满/横屏等比适配）+ 同一个 `PlaybackEngine`（内核记忆、CENC、带头代理、恢复阶梯全走现成逻辑）；会话组装抽成 `StationPlaybackFactory` 静态工厂（与详情页 makeSession/resolveRequest/requestFromPlan 逐项同语义，详情页自身实现一行未动）；弹幕不在流内渲染（会话仍注入弹幕数据源，供点开后的全屏页用）。耦合说明：`PlayerPage` 本体（控件层/手势/面板状态）与全屏页强耦合、无法整页嵌入流内条目，故流内采用「同表面 + 同引擎 + 同会话工厂」的最小复用，控件与手势只在全屏页提供。

待真机验清单：① 控件：播放中点一下唤出控件，应立即出现并停留 ≥ 5 秒；唤出后立刻点返回/小窗能点中；连点两下（双击快进/中央播停）后控件显隐与点按前一致、不闪没。② 软件内核小窗（带密钥短剧）：点小窗应能进（控制器刚重建时会稍等 possible 翻真后自动进），或给出明确 toast；切后台应自动进小窗；验后看诊断日记有无「小窗系统已开始查询回放状态」。③ 系统内核小窗（带头直链内容）：首次点小窗先换直连条目再进窗；若某集曾直连失败回退，再点一次小窗应重新尝试而不是永久发暗；慢网络下点小窗等 6 秒内应有结果（进窗或 toast）。④ 冷启动：杀掉 App 重开，有缓存时首页应秒显上次内容、随后自动刷新；首次安装无缓存时显示骨架而非整屏转圈；断网冷启动有缓存时保留缓存内容不报错。⑤ 推荐流：打开站源页默认是竖滑流，滑到一条自动有声播放（有历史的接续集数/进度）；上下滑切换顺畅、滑走即停；点条目进全屏且接续同一集同一进度，全屏返回后流内续放对齐；解析失败的条目显示占位、点按可重试不自动跳条；切到网格模式原分类/格子/详情入口都在，网格与流数据一致。

## 修复轮 18（2026-12-01）：推荐流不播放/全屏沉浸/离开暂停 + 横屏模糊背景 + 小窗第三修 + 播放内核三档（2.0.2 build 12）

版本口径：本轮起版本号迭代为 **2.0.2**、build **12**。来源：2.0.1 真机验收（冷启动秒显 ✓；推荐流不播放 ✗、且不是全屏 ✗）+ 用户新要求（真全屏沉浸、控件胶囊悬浮、离开自动暂停、横屏视频上下空白用封面模糊背景填充）+ 小窗第三轮修复（2.0.1 诊断日记实锤）+ 用户拍板在「我的 → 播放」加播放内核三档选择（自动/系统/软件，默认自动；双内核保留——先定的单内核方案已被用户改口取消，未删任何内核代码）。逐项状态如下（「已修」只代表代码侧改完，真机结论以用户复测为准；本机无 Xcode，本轮改动未本地编译验证，靠 CI 构建验证）：

1. **推荐流不播放**（已修，待真机验）：根因定案——`FeedCellView.onDisappear` 无条件调 `engine.shutdown()`，而 shutdown 是一次性关停（卸下当前条目、失效全部 KVO、关停资源代理、取消恢复任务，`PlaybackEngine.shutdown()`）。首屏布局未稳时（条目高度靠 `containerRelativeFrame`、真机塌陷）LazyVStack 会回收/重建条目视图，活动条目在「详情 + 取址」数秒网络等待里只要被回收一次，引擎即被永久关死；条目以同一 identity 回来时 @State 保留（started/会话都在，与真机截图「第 1 集标签在、不转圈、不报错、只有封面」逐项吻合），重入分支却只 `engine.play()` 不重新 load——系统内核条目已被卸下、软件内核的 softwareControl 已随表面拆除置 nil，play 两头落空且全链无恢复路径。改（`Views/StationFeed.swift`）：① 条目消失只暂停，关停改为 2 秒延迟且可被重新出现/打开全屏盖取消，真回收靠表面 dismantle 与引擎 deinit 收尾；② 激活加重入验活（引擎已 idle 时整段重新激活，不再只 play 空转）、代次守门（滑走后在途的旧激活在每个 await 后无声收手）、并发守门（activating）；③ 激活全链落日记（开始拉详情/详情到手/取址失败原因/装载引擎），下个回合凭日记即可定位卡在哪一环。
2. **推荐流真全屏沉浸**（已修，待真机验）：① 条目高度改 GeometryReader 实测整屏高逐条钉死、流整体忽略安全区（画面上下出血到边、滑过标签栏下方），废弃塌陷的 `containerRelativeFrame`；分页吸附不变。② 站源页推荐流模式下页头（「首页」标题、站源/文件源切换、推荐流/网格切换）改悬浮胶囊组叠在画面顶部（标题进玻璃胶囊，与播放页胶囊同口径），不占布局高度（`Views/HomeView.swift` 的 ZStack + floatingHeader）；网格/文件源模式恢复原页头在流内布局，一行未删。底部标签栏是 iOS 26 TabView 原生悬浮胶囊，未动。视频在条目内的填充规则沿用引擎现有 fit（竖屏裁切铺满/横屏等比），未改引擎。
3. **离开自动暂停**（已修，待真机验）：新增 `FeedPlaybackGate` 挂起闸门（`Views/StationFeed.swift`），挂起条件在流视图一处汇总——切标签页（`ContentView` 的 TabView selection 提成共享 `TabSelectionStore` 注入环境；TabView 切标签不触发子页 onDisappear，这是唯一可靠信号）、推入子页（页头搜索点按同时置 HomeView 的 navSuspended，返回时根视图 onAppear 复位）、App 进后台（scenePhase）、流被切走（onDisappear）。当前条一律暂停；回来且该条仍是当前条时经既有激活重入恢复播放；取址期间被挂起的不装载、恢复时整段重来。点条目进全屏播放页时流内先暂停的既有行为保留，不与全屏页同时出声。
4. **横屏播放上下空白背景**（已修，待真机验）：播放页底垫改为剧目封面模糊背景（`Player/PlayerView.swift`）：会话新增 `coverURL`（站源工厂与详情页 makeSession 填入），底图复用现有封面加载管线 `CoverImageView`（与详情页/推荐流同一套），全屏铺底 + 强模糊（radius 36）+ 压暗 45%，1.08 倍放大防模糊露边；系统内核表面容器底色在有封面时改透明（`PlayerLayerView.backdropTransparent`），软件内核渲染视图底色置透明，空白区透出模糊封面。竖屏视频铺满时背景被完全盖住、无副作用；无封面的会话（文件/下载）回落纯黑。竖屏全屏与横屏全屏不处理（本就铺满）。
5. **小窗第三修（软件内核链）**（已修，待真机验）：2.0.1 真机日记实锤——CENC 1080P 播放健康（ready、位置推进），但点小窗两次都是 possible=false、系统从未查询回放状态。对照 KSPlayer 2.3.4 源码逐环核对后定案三点：① 桥取源门槛 `kernelIsPresented()` 查的是内核渲染视图（MetalPlayView）的 window/frame——同一日记里心跳报「未上屏」与首帧行「window 有 · frame 402×874」互相矛盾，该判据在真机上不可靠；图层被内核更换后，桥每次 refresh 都先过这道门，门不过就守着旧图层控制器不重建，possible 终生为假。改：判据换成本 App 容器的入窗状态（SwiftUI 真正摆上屏的视图），图层是否在吃帧改由独立健康行取证。② 采样层 failed 无人恢复：旧版全仓没有任何地方对进入 failed 的 displayLayer 做 flush/重建；改：桥在每次核对时检查绑定层状态，failed 即 flush 一次并记日记，恢复渲染再记一行。③ 帧通路的硬限制（源码实证，非本 App 可改）：`MetalPlayView.draw` 只在帧带 CVPixelBuffer 时才 enqueue 进采样层；FFmpeg 软解的 10 位平面格式帧（YUV420P10LE 等，`leftShift=6`）经 `VideoSwresample.transfer` 产出的是 `PixelBuffer` 类、其 `cvPixelBuffer` 恒为 nil（`PixelBufferProtocol.swift:174`），这类内容帧只走 Metal 直渲、采样层永远无帧、小窗在 KSPlayer 2.3.4 下无解——本轮起桥的健康行会把这一状态原样写进日记（「帧无 CVPixelBuffer（帧只走 Metal 直渲，采样层无帧）」），真机一看便知是不是撞上它。音频会话已核实无问题（App 与 KSPlayer 两侧都是 .playback/.moviePlayback + setActive(true)）；系统内核链保持轮 17 实现未动。全链埋点：按钮点击带当前内核、possible 变化带层身份与状态、采样层健康行（层身份/状态/possible/帧形态，仅变化时落）、控制器自建带绑定层身份、启动/看门狗/代理回调与错误原文（既有）。
6. **播放内核三档**（新增，待真机验）：「我的 → 播放」新增「播放内核」选择（`Views/MineView.swift` + `SettingsStore.kernelPreference` 落盘 settings.json，引擎侧经 `KernelPreferenceStore` 镜像读取）。选核判断收敛到 `PlaybackEngine.openWithRouting` 一处：自动 = 原行为（密钥固定软件、来源记忆、失败自动换核）；强制系统/软件 = 所有计划先走所选内核，失败链的跨核兜底（探针分流、格式拒收换核、多次失败换核、软件失败回系统）在强制档一律关闭、如实落失败页；结构上播不了的两种组合不静默换核——带 CENC 密钥选了系统、只有播放列表文本选了软件——经日记 + 播放页 toast 明示后才回退（本轮选定「明示后回退」，不直接失败）。

待真机验清单：① 推荐流首屏自动播：冷启动进站源页，第一条应自动有声播放（不再只停封面）；若仍不出画面，导出诊断日记看「推荐流激活开始/详情到手/已取址，装载引擎」三行缺哪一行。② 滑动跟随：上下滑一切一停、滑回续放不重新解析；一屏严格一条、上下出血到边。③ 全屏沉浸与胶囊：推荐流模式下页头三件套是悬浮胶囊叠在画面上、不占高度；切到网格模式页头回原布局、分类/格子/详情入口都在。④ 离开暂停：流播放中切到其他标签页、点搜索进子页、按 Home 进后台，三种情况都应暂停；回到推荐流且仍是那一条时恢复播放；点条目进全屏页时流内不发声、不与全屏页同时出声。⑤ 横屏模糊背景：竖屏打开一条横屏视频全屏播放，上下空白应是该剧封面的模糊压暗图、不再纯黑（系统/软件内核各验一条）；竖屏视频仍铺满无变化。⑥ 控件/小窗/云盘复验：控件唤出停留 ≥ 5 秒（轮 17 修复复验）；移动云盘点播（轮 16 修复复验）。⑦ 小窗（头号验收项）：软件内核播一条普通 8 位内容点小窗，应能进能回；验后看诊断日记应依次出现「小窗按钮点击（当前内核：软件内核）」「软件内核小窗桥已自建控制器（绑定层 …）」「软件内核小窗采样层：… 帧带 CVPixelBuffer」「软件内核小窗 possible 变为 true」「小窗系统已开始查询回放状态」「软件内核小窗已开始」——缺哪条断点在哪：没有「自建控制器」= 源没就绪（容器未入窗）；采样层行显示「帧无 CVPixelBuffer」= 该内容是 10 位平面格式、KSPlayer 限制（换一条 8 位内容验）；有帧但 possible 不翻真且无「系统已开始查询」= 系统未评估，看采样层状态是否 failed/有无 flush 恢复行；系统内核内容点小窗走轮 17 链（直连互换 + 重试），日记看「系统内核小窗」组。⑧ 内核三档：设置切「系统内核」各播一条普通内容（应走系统内核）与一条 CENC 内容（应弹出「已改用软件内核播放」提示并正常播）；切「软件内核」各播一条普通内容（走软件内核）与一条 CENC 内容（走软件内核、无提示）；切回「自动」行为与本轮前一致。

## 修复轮 19（2026-12-01）：纯布局轮——播放页溢出根因 + 胶囊合并 + 首页悬浮页头收拢 + 推荐流底部避让（2.0.3 build 13）

版本口径：本轮起版本号迭代为 **2.0.3**、build **13**。来源：2.0.2 真机验收（推荐流能播 ✓、全屏接续 ✓、控件能出 ✓；布局坏了 ✗）+ 用户原话「布局都出现问题了，你好好修复一下布局合理，可以合并一个胶囊的合并」+ 用户 21:13 补充「短剧名称缩在最下面」（剧名归位）。本轮纯布局：播放逻辑、激活链、FeedPlaybackGate、双内核小窗链、内核三档、控件守门一律未动。逐项状态如下（「已修」只代表代码侧改完，真机结论以用户复测为准；本机无 Xcode，本轮改动未本地编译验证，靠 CI 构建验证）：

1. **播放页顶/底栏横向溢出**（已修，待真机验）：根因定案（真机截图逐元素量图反推，误差 ≤3pt）——控件层实际按 ≈540pt 宽布局、屏幕逻辑宽只有 402pt，居中后两侧各裁 ≈69pt。证据链：剧名起点实测 16pt（设计 64pt）、时钟右缘/小窗钮右缘/集数条月亮钮/底部时间行起点全部只在「布局宽 540、居中偏移 69」一个模型下同时吻合；540 = 正在播的视频 1080 宽 ÷ 2。机制：`PlayerPage.body` 的 ZStack 同时挂着播放表面（UIViewRepresentable，其 fitting 尺寸随视频维度走）与控件层 `chrome` 的 GeometryReader，控件层直接吃 ZStack 协商尺寸、从未钉死窗口尺寸，协商被表面撑大后顶/底栏按 540 布局再被屏居中裁切。放大器：顶栏三个按钮各自 `.buttonStyle(.glass)`，样式自带内边距把每个按钮布局尺寸撑到 ≈67pt（量得小窗/设置两钮中心距 75 = 67+8）。改（`Player/PlayerView.swift`）：① 新增 `windowSize`（与轮 6 的 `windowSafeInsets` 同源、共用 keyWindow），chrome 的栏体 VStack 与锁钮行一律 `.frame` 钉死窗口尺寸、在 chrome 内层 ZStack 里双向居中（协商层再宽，居中点与窗口中心重合、栏体正好落回屏内）；纵横判定也改读窗口尺寸；取不到窗口才回落 GeometryReader 实测值。② 顶栏按钮改 plain（见下条），玻璃样式不再参与布局。
2. **播放页胶囊合并**（已做，待真机验）：顶栏只剩左右两个玻璃胶囊（高 44）：左 = 返回 + 剧名（16pt 半粗、整行截断），右 = 网速（开启时）/ 时钟 / 小窗 / 设置，图标字形 16pt、命中框 38×44（44 是命中高、不是视觉直径）。竖屏底栏把旧「玻璃控制块 + 独立集数条」两条宽条合并成一个圆角 24 玻璃胶囊：控制行（上下集/播放/时间/倍速/选集，与旧控制行同一批控件）+ 进度行 + 集数小字行（「第 X 集」小字 + 选集入口 + 定时菜单紧凑版）；小窗入口只保留顶栏右胶囊一处（集数条里的重复小窗钮删除，功能不变）。横屏底栏整行工具栏同样收进一个圆角 24 胶囊。`sleepMenu` 参数化出 48/30 两种标签高，菜单内容未动。
3. **剧名归位**（已做，待真机验，用户 21:13 定）：播放页剧名只在顶栏左胶囊作主标题（`displayTitle`，原有数据源未动）；底部胶囊不再放剧名全名，最多「第 X 集」小字（新增 `currentEpisodeCaption`；旧 `episodeStripTitle` 的「选集 · 第 X 集」随集数条删除）。推荐流：剧名在简介上方、headline 整行显示（原顺序即如此，本轮随信息区整体上移后回到标签栏上方留白区内、完整成行）。
4. **首页悬浮页头收拢**（已做，待真机验）：轮 18 的悬浮页头是三件各自带玻璃的散件（标题胶囊左上、分段控件左中、模式切换靠 Spacer 顶到右侧单独一行），真机量图与设计值逐项吻合（模式切换顶边 ≈161pt）——「散落」是设计形态本身：三件套在全屏特写画面上占三个高度、模式切换正压人物额头。改（`Views/HomeView.swift`）：收成一个圆角 24 玻璃容器——第一行「首页」标题 + 眼睛/搜索（容器内不再各自带玻璃圆底，36×36 命中框），第二行站源/文件源分段 + 推荐流/网格并排（抽出无 Spacer 的 `stationModeToggleInline` 共用），容器左右边距 16 与页面内容对齐、顶边贴安全区下 4pt；网格/文件源的流内页头未动。
5. **推荐流底部被标签栏遮挡**（已修，待真机验）：`FeedCellView` 信息区旧底边距只有 18pt，而系统悬浮标签栏上沿距屏底 ≈84pt（图 B 实测），简介整行钻到标签栏后被压住、左右裁切。改（`Views/StationFeed.swift`）：底边距改 `feedBottomInset` = 窗口安全区底（真机 34，读 UIKit key window，与播放页同源；本视图链整体 ignoresSafeArea、SwiftUI 安全区恒 0 不可用）+ 标签栏区 62 = 96，信息区底边落在标签栏上沿上方 ≈12pt；简介 `lineLimit` 1 → 2（超出两行省略）；底部渐变罩 190 → 250 托住上移后的文字。

待真机验清单：① 播放页顶栏：唤出控件，顶栏应只有左右两个胶囊、完整在屏内（返回钮与设置钮都不被裁），剧名在左胶囊内整行显示（超长截断）。② 播放页底栏：底部只有一个胶囊（控制行 + 进度条 + 「第 X 集」小字一行），无第二条分离宽条；胶囊左右距屏边各 12pt、下沿在 Home 指示条上方。③ 横屏：旋转到横屏，顶栏两胶囊与底部工具栏胶囊都不溢出（刘海侧边距正常）。④ 首页推荐流：页头是一个完整容器（两行都在同一块玻璃里），不再有散落胶囊压额头；容器内搜索/眼睛/分段/模式切换都可点、搜索推入后流暂停的旧行为不变。⑤ 推荐流底部：剧名整行在简介上方、简介最多两行、整区在标签栏上方完整可见（不钻到标签栏后）。⑥ 回归项：控件唤出停留与自动隐藏（轮 17）、点条目进全屏接续、离开流暂停（轮 18）、小窗（顶栏右胶囊内入口）与内核三档行为应与 2.0.2 一致、无回退。

## 修复轮 20（2026-12-01）：小窗控制器侧断点 + 表面层源头治理 + 推荐流文字裁切 + 横屏控件口径 + 历史筛选 + 长按倍速开关（2.0.4 build 14）

版本口径：本轮起版本号迭代为 **2.0.4**、build **14**。来源：2.0.3 真机验收（竖屏播放页双胶囊 ✓、模糊背景 ✓；新四问题：推荐流底部文字仍横向裁切、首页页头容器过高过实遮脸、横版视频竖屏播左右缺失、横屏全屏控件布局不合理）+ 轮 19 前排队的历史页来源筛选两条 + 小窗控制器侧断点（2.0.2 日记定性，用户定「小窗必须好使用」为头号项）+ 用户 21:52 追加长按倍速开关。逐项状态如下（「已修」只代表代码侧改完，真机结论以用户复测为准；本机无 Xcode，本轮改动未本地编译验证，靠 CI 构建验证）：

1. **小窗控制器侧断点（头号项）**（已修，待真机验）：2.0.2 日记定性——主力 CENC 短剧 hevc **yuv420p（8 位）**、采样层 rendering、帧带 CVPixelBuffer 有帧可吃，possible 却恒 false（10 位硬限制已排除）。代码侧定案机制：桥的控制器在容器入窗瞬间即自建（`refreshController` 由入窗回调驱动），那时采样层往往还没吃到第一帧、**没有格式描述**；旧逻辑只在「层实例变化」时重建，格式描述后来在同一层上出现也不重建——在无格式层上建成的控制器，系统对它的 possible 评估可能终生不翻真。改（`Player/SoftwarePlayerView.swift`）：① 控制器改为**层拿到格式描述之后才自建**（无格式时记一行「延后自建」日记、等进度回调驱动的下一次核对再建）；② 同层也要重建：建成时无格式→现有格式、或格式尺寸变化（中途换分辨率）都按现层重建控制器（小窗进行中不重建）；③ 待启动补启兜底：新控制器开局 possible 即为真时 KVO「变化」回调会被去重吞掉、待启动登记卡到 6 秒看门狗——`buildController` 末尾对 possible 已真者主动汇一次待启动消费；④ 健康行补齐同行对照：采样层健康行新增「控制器绑层 同层 / 具体层 ID（与本行层不同）」+ `readyForDisplay` + 格式尺寸，下回合一眼定案。未动解码路径、未动 KSPlayer 本体、轮 18 的 failed-flush 与取源门槛保留。
2. **横版视频竖屏播画面左右缺失（表面层源头治理）**（已修，待真机验）：与轮 19 控件层溢出同源——播放表面（UIViewRepresentable）的 fitting 尺寸随视频维度走（1080 宽 → ≈540pt），容器被撑得比屏宽、居中后画面左右各裁 ≈69pt；轮 19 只钉了控件层（绕开），本轮钉源头（`Player/PlayerView.swift`）：双内核表面一律 `.frame` 钉死窗口尺寸（取不到窗口回落旧行为），容器 = 真实屏宽后 `.auto` 等比 fit 在屏内完整呈现整幅画面、上下透出轮 18 的封面模糊背景；轮 19 的控件层钉死保留（双保险）。弹幕画面矩形同步改按窗口尺寸算（旧版吃协商尺寸、弹幕同样左右出界）。竖版视频与横屏全屏的呈现规则不变。
3. **推荐流底部文字横向裁切**（已修，待真机验）：量图定案——简介字号未放大（字宽实测 12pt = .caption 原值）、每行实排 42 字以上而屏内应为 30 字（(402−32)÷12），即文字按 ≈540pt 宽排版后居中裁切，与条目 5 同源：`FeedCellView` 的 ZStack 被播放表面 fitting 撑宽，信息层 `frame(maxWidth:.infinity)` 吃了膨胀宽、横向 padding 还加在 frame 外侧。**回答用户的问题：不是全屏导致的**——轮 18 的全屏只改条目高度与分页，裁切根因是条目内部协商宽膨胀（2.0.2 播放页同病，轮 19 只钉了播放页、没钉推荐流条目）。改（`Views/StationFeed.swift`）：条目实测尺寸由外层 GeometryReader 传入，封面 / 双内核表面 / 信息层一律按它钉死；信息层改为横向 padding 收进钉死宽度内（文字区 = 条目宽 − 32）。剧名整行、简介两行不出界。
4. **首页页头容器过高过实遮脸**（已改，待真机验）：`Views/HomeView.swift` 悬浮页头压缩——行间距 8→6、纵向内边距 10→6、悬浮按钮命中框 36→32，总高压缩约 14pt；容器玻璃由 `.regular` 换 `.clear`（高透变体，专为压媒体设计），内部分段/切换钮保留各自玻璃保证可读。单行放不下（分段 + 切换 + 搜索实测超屏宽），两行形态保留；网格/文件源的流内页头未动。
5. **横屏全屏控件单独口径**（已改，待真机验）：`Player/PlayerView.swift`——① 顶栏：横屏时剧名限宽 200pt 截断，长剧名不再把右胶囊挤出屏（竖屏不限、与 2.0.3 已验形态一致）；② 弹幕避让：横屏且控件显示时，弹幕盒子下移避开顶栏高度（安全区顶 + 56），不再与顶栏胶囊叠压，控件隐藏后弹幕回完整画面矩形（本轮选定「控件显时弹幕避让」口径）；③ 底栏：横屏底部胶囊宽度钉满栏体内容宽（`.frame(maxWidth:.infinity)` 后再上玻璃），贴底安全区、左右与顶栏对齐，不悬空不缩水；④ 工具栏分组：主控制（上下集/播放/时间）与功能组（清晰度/倍速/比例/选集/定时/小窗）之间加竖分隔线，一眼分开。竖屏布局未动。
6. **历史页来源筛选**（已修，待真机验）：`Views/HistoryView.swift`——① chip 只列当前实际存在的来源：`sourceOptions` 改按已装模块（`moduleStore.modules`）过滤历史里出现过的源，模块已卸载的源不再显示；当前选中的筛选源消失时自动回落「全部来源」。② chip 行左缘裁切：真机图量得整行左移 ≈43pt（首 chip 被切掉「全」字，恰为首 chip 宽之半），同页搜索框/网格左缘都在 16pt 正常——偏移只在横向 ScrollView 内部；修法：横向边距改走 `contentMargins`（滚动内容口径）+ `ScrollViewReader` 在出现时把首 chip 锚定左缘，初始偏移确定性归零。
7. **长按倍速开关**（新增，用户 21:52 追加）：「我的 → 播放 → 手势与显示」新增「长按倍速」开关（`SettingsStore.longPressBoostEnabled`，落盘 settings.json、缺省 true，与其他播放设置同口径）；原「长按倍速」倍率选择改名「长按倍速倍率」，开关关闭时置灰。播放页手势层只在长按倍速的 `pressing` 闭包加这一条守门条件——关掉后长按不触发临时倍速、不弹倍速徽章；单击/双击/滑动手势一律未动。
8. **模块登录只预留入口**（新增，用户 22:00 追加）：宿主只做通用入口位——manifest 新增可选字段 `loginEntry`（字符串，缺失/空串 = 无入口，老模块不受影响），值是点按时经既有 `account(command, payload)` 通道交给模块的命令名；资源页模块卡片仅当模块声明了 `loginEntry` 时多一个「模块登录」按钮，点按唤起模块自己的登录流程：模块返回 `{url}`（http/https）时在应用内打开模块自有登录页（纯呈现的 WKWebView）、返回 `{message}` 或字符串时展示文案、其余结果视为已唤起。硬边界：宿主不写任何具体服务的登录协议、不仿签名、不碰设备注册、不提供第三方账号凭据输入框、不读登录页 Cookie、不收集/存储第三方账号密码或令牌；未声明的模块无入口、现状不变。

待真机验清单：① 小窗（头号验收项）：软件内核播一条普通短剧点小窗，应能真进能回；导出诊断日记核对——应出现「采样层尚无格式描述，控制器延后自建」（早期）→「桥已自建控制器（… 格式 1920x1080）」→ 健康行带「readyForDisplay true · 格式 1920x1080 · 控制器绑层 同层」→「possible 变为 true」→「小窗系统已开始查询回放状态」→「软件内核小窗已开始」；若出现「绑定层格式描述变化 … 重建控制器」属预期（格式晚到/换分辨率时各一次）。② 横版视频竖屏播：打开一条横版视频（如 16:9 电影/动漫），整幅画面应完整可见、左右不缺，上下空白是封面模糊背景（双内核各验一条）。③ 推荐流文字：剧名整行显示、简介两行完整不出界（左右各留 16pt）。④ 首页页头：容器明显变矮变透，人物脸不再被整块盖住；分段/切换/搜索照常可点。⑤ 横屏全屏：旋转横屏唤出控件——顶栏两胶囊完整在屏内、长剧名截断不挤右胶囊；弹幕不压顶栏（控件在时弹幕从顶栏下方开始）；底部胶囊贴底满宽、主控制与功能组之间有竖分隔线。⑥ 历史页：来源 chip 只剩还装着的模块源（先卸一个模块再看：它的 chip 应消失；若正筛着它，自动回「全部来源」）；chip 行首个「全部来源」完整显示、不被左缘切。⑦ 长按倍速开关：「我的 → 播放」关掉「长按倍速」→ 播放页长按不加速、无倍速徽章；打开 → 长按加速如旧（倍率按「长按倍速倍率」）。⑧ 模块登录入口：装一个在 manifest.json 里声明了 `loginEntry` 的模块 → 资源页该模块卡片出现「模块登录」按钮，点按能唤起模块自己的登录流程（模块返回登录页地址时在应用内打开该页）；未声明 `loginEntry` 的模块卡片无此按钮、与旧版一致。⑨ 回归项：控件停留/守门（轮 17）、推荐流自动播与离开暂停（轮 18）、竖屏播放页双胶囊形态（轮 19）、内核三档、移动云盘点播应与 2.0.3 一致、无回退。

## 全量对齐表（2026-11-27 修复轮 5 结束时状态）

状态含义：**已对齐** = 与 Flutter 版行为一致；**本轮补齐** = 本轮
（修复轮 2）新补上；**仍缺** = 未实现，后面括号里是具体技术原因。

### 播放页（以 Flutter PlayerSurface 为唯一规格）

| 条目 | 状态 | 说明 |
|---|---|---|
| 控件层 | 本轮补齐 | 旧版 AVPlayerViewController 自带控件与自绘顶栏叠加（左上角控键重叠的元凶）已废弃；改为 AVPlayerLayer + 单一自绘控件层 |
| 顶部栏 | 本轮补齐 | 返回玻璃圆钮 + 剧名（17pt semibold，不带集号）+ 画中画钮 + 设置齿轮；无标题玻璃胶囊；修复轮 3：整层改按真实安全区落位（top = 安全区顶，元素间距 8），旧版 ignoresSafeArea + 写死 10pt 边距会撞灵动岛 |
| 状态行（网速/时钟） | 本轮补齐 | 全屏控件可见时按偏好显示：网速取 accessLog 观测码率（KB/s、MB/s），时钟为 HH:mm 墙钟 |
| 点按显隐 | 本轮补齐 | 单击 300ms 延迟切换（等双击判定），播放中自动隐藏（原 3 秒对齐 Flutter，修复轮 12 用户拍板改 5 秒；轮 12 另补拖进度条守门与控件区任意点按重置计时、旋转尺寸变化重显并重新计时），暂停/卡顿/未就绪常显；修复轮 15：隐藏判据改统一口径「距最后一次控件层交互 ≥ 5 秒」+ 计时代次校验（根除孤儿计时），Menu 展开纳入守门（展开中不隐藏），单击 toggle 加代次校验，isPlaying 翻转不再整表重排计时；修复轮 16：单击改即时 toggle（删掉 0.3 秒延迟——延迟让第一下点按无反馈、用户连点第二下，排队 toggle 把刚唤出的控件随即关掉，真机「点出来就没、返回点不到」），双击第二拍靠时间窗识别、不 toggle 只恢复序列开始前显隐；新增 controlsShownAt 唤出时刻作隐藏计时可信起点（距唤出 < 5 秒绝不隐藏、控件已隐藏时计时直接退出） |
| 双击快进/快退 | 本轮补齐 | 左右四分之一区 ±10 秒连击累积（700ms 提交窗口），徽标「快进/快退 N 秒」；中区双击切播放；受 doubleTapSeek 偏好开关 |
| 长按倍速 | 本轮补齐 | 长按以 boostSpeed（默认 2.0x）播放，徽标「倍速播放中」，松手恢复；修复轮 20 加开关（「我的 → 播放 → 长按倍速」，默认开，关掉后长按不触发临时倍速，倍率选择改名「长按倍速倍率」） |
| 横滑进度 | 本轮补齐 | 全宽跨度 min(时长,120s)，徽标「目标 / 时长」，松手 seek |
| 竖滑亮度/音量 | 本轮补齐 | 左半亮度（UIScreen）、右半音量（系统音量视图滑杆），徽标为图标 + 120px 进度条；swipeLevels 关闭且 swipeEpisodes 开启时竖滑切集（60pt 阈值，文案「松手播放下一集/上一集」「已经是第一/最后一集」与 Flutter 一致） |
| 底部进度条 | 本轮补齐 | 渐变罩（修复轮 3 改全出血独立层：竖屏高 220、横屏高 150，透明→78% 黑；顶罩竖屏 130/横屏 110）上：滑杆（主色）+ 缓冲位置副轨 + 时间 `位置 / 时长`（13px）；底栏本体按安全区底落位，不再压 Home 指示条 |
| 底部工具栏 | 本轮补齐 | 横屏：上一集 / 播放暂停（48 槽 30 图标）/ 下一集 / 时间 / 清晰度菜单 / 倍速菜单（粗体）/ 画面比例菜单 / 选集 / 定时停止菜单 / 画中画。修复轮 3 竖屏按 Flutter 竖屏页拆分：玻璃控制块（圆角 20）只放上下集/播放/时间/倍速/选集 + 进度行，下方独立集数条放选集入口/定时/小窗；清晰度/画面比例在设置面板 |
| 选集入口 | 本轮补齐 | 工具栏选集钮打开选集面板（网格，当前集高亮），对齐 Flutter 横屏侧栏 EpisodeGrid |
| 锁定 | 本轮补齐 | 中左侧锁钮；锁定后只剩锁图标（点屏探出），文案「已锁定，点屏幕显示锁图标」「已锁定，点击锁图标解锁」「已解锁」与 Flutter 一致；修复轮 3：锁定态探出位置竖屏改右上角（安全区顶 + 6、右 12，对齐 PlayerLockOverlay 竖屏 alignments），旧版落在屏幕正中 |
| 暂停标记 | 本轮补齐 | 横屏 68pt 玻璃圆钮 + 播放图标，右 20 / 底 92；修复轮 3：竖屏改屏幕中央 72pt 玻璃圆钮（对齐 Flutter 竖屏页中央大播放钮，材质改原生液态玻璃） |
| 卡顿指示 | 本轮补齐 | 已就绪且卡顿时中央只转圈（对齐 Flutter stall 态） |
| 加载状态 | 本轮补齐 | 半透明黑遮罩 + 转圈 + 加载文案（「正在准备播放」/恢复时「正在重新获取播放地址」「正在切换备用线路」，与 Flutter 一致）；1.7 云盘修复：加载遮罩加常驻「返回」按钮（saveProgressNow → 暂停 → dismiss，与失败页一致），加载多久都能退出，不再困死黑屏 |
| 失败状态 | 本轮补齐 | 90% 黑遮罩 + 标题「暂时无法播放」+ 症状文案与原始错误 + 「重试」（本地为「重试本地播放」）/「从头播放」（进度 > 0 时）/「改为在线播放」（本地失败且有在线回退时），与 Flutter 一致 |
| 加载超时 | 本轮补齐 | 30 秒未就绪且无进度 → 超时失败进错误状态，不再无限「加载中」 |
| 错误原文透出 | 本轮补齐 | AVPlayerItem 的系统错误原文（含错误日志 errorComment）进失败文案；切集取址失败的模块原始错误以 toast 透出（旧版 resolveRequest 静默吞错已修） |
| 画中画 | 已修（修复轮 11/12/13），待真机验 | 系统内核 AVPictureInPictureController（系统托管）；软件内核轮 11 起经 SoftwarePiPBridge 接管，轮 12 改现取现用 + 重接管；轮 13 查明 1.6 真机主因——KSPlayer 的 PiP 控制器在渲染视图入窗前被懒建、绑死未入窗的 displayLayer 且终生不换（跨集复用同一 videoOutput），isPictureInPicturePossible 终生为 false，按钮与自动小窗同源失效；改桥为图层入窗后自建 AVPictureInPictureController（ContentSource）+ 回放委托转发代理 + 图层更换时重建（小窗中不重建），possible 变化/启动失败全程日记（failedToStart 带 NSError 域/码）+ 1.2 秒看门狗，手动启动失败给页面 toast；系统内核桥同口径补强；按钮改三处常显（未就绪半透明 0.45），切后台兜底不再以 possible 为门槛；双桥自动小窗标志统一跟随 App「自动画中画」设置（系统内核轮 12 补设 canStartPictureInPictureAutomaticallyFromInline），该设置轮 12 起默认开（用户拍板），轮 13 加一次性迁移（autoPipDefaultV2Applied）让从旧版覆盖安装、已存 false 的用户真正默认开、之后以用户设置为准；仍存两条 possible 死路：10-bit 软件解码内容 displayLayer 收不到帧、设备级画中画被系统设置关闭（判别靠日记，见轮 13 章节）；PiP 中退出页面由 PlaybackKeepAlive 托管引擎续播 |
| 全屏按钮 | 已对齐（结构等效） | 原生播放页本身即全屏呈现，Flutter 的「进全屏」动作在此结构下恒成立，未摆按钮 |
| 竖屏样式页 | 仍缺（结构差异） | Flutter 竖屏页是纵滑切集 PageView + 下半部剧目信息区，原生播放页是单一全屏页；修复轮 3 已把竖屏 chrome 的位置/安全区逐项对位（顶栏、玻璃控制块 + 集数条、中央暂停钮、右上锁钮、徽章位置），纵滑切集与竖屏页下方的剧目信息区未移植 |
| 弹幕 | 已对齐（同为不支持） | Flutter 的 danmakuSupported 只认内置 SourceSite 注册表，JS 模块源恒为 false；原生只有 JS 模块源，同样无弹幕入口（不摆假开关） |
| 投屏 | 仍缺（能力来源不同） | Flutter 投屏按内置源能力出现，JS 模块桥没有投屏能力声明；原生未提供（系统控制中心的 AirPlay 仍可用） |

### 播放设置面板（Flutter playback_sheets.dart 逐项）

| 条目 | 状态 | 说明 |
|---|---|---|
| 倍速 | 本轮补齐 | [0.5, 0.75, 1.0, 1.1, 1.25, 1.5, 2.0, 3.0]，选中写回偏好 |
| 清晰度 | 本轮补齐 | 计划变体逐项列出，切换即以变体地址在当前进度重开；计划现在保留全部变体（旧版解析时丢弃） |
| 画面比例 | 本轮补齐 | 自动/拉伸/裁切/等宽/等高/原始/4:3/16:9 八项，按 Flutter VideoFit 尺寸规则算 AVPlayerLayer 帧 |
| 画面调节 | 本轮补齐 | 亮度/对比度/饱和度 -100..100：AVPlayerItem 视频合成 + CIColorControls 实时生效（非假滑杆）；全 0 时撤合成。软件内核下不生效（无对应合成通道，见修复轮 5 续的差异清单） |
| A-B 循环 | 本轮补齐 | 设 A 点 / 设 B 点（B 需先有 A）/ 清除，引擎周期检查到 B 即跳回 A |
| 截图 | 本轮补齐 | AVAssetImageGenerator 抓当前帧存应用文件 screenshots/，结果 toast「已保存：路径」/「截图失败」（与 Flutter 一致）；软件内核下走内核的当前帧接口（thumbnailImageAtCurrentTime），同一落盘路径 |
| 音轨 | 本轮补齐 | 多音轨时列出可听选择组并可切换 |
| 字幕选择 | 本轮补齐 | 有字幕轨时列出（关闭 + 各轨）并可切换 |
| 字幕延迟 | 仍缺（平台无 API） | AVFoundation/AVPlayer 没有字幕延迟接口（mpv 有 setProperty("sub-delay")，AVPlayer 无对应物，HLS 内嵌字幕无法逐轨偏移）；面板中以一行文字明示不可用，不摆假滑杆 |
| 定时停止 | 本轮补齐 | 关闭/播完本集/15/30/60/90 分钟；节目标题随状态变「定时停止 · HH:mm 暂停」「定时停止 · 本集播完后暂停」（与 Flutter 一致） |
| 小窗播放 | 本轮补齐 | 面板行 + 顶栏/工具栏钮，均走系统 PiP |
| 锁定屏幕 | 本轮补齐 | 面板行，与工具层锁钮同一状态 |

### 黑屏根因与播放恢复

| 条目 | 状态 | 说明 |
|---|---|---|
| HLS 分片不继承 headers | 本轮补齐（主因） | 旧版 AVURLAsset 的 HTTP 头只作用于首个请求，变体列表/分片无 Cookie/UA/Referer，鉴权 CDN 直接 403 → 黑屏无限「加载中」。现实现 AVAssetResourceLoaderDelegate 资源代理（自定义 scheme）：全部子请求带头重发，播放列表响应做地址改写保证每个分片都回到代理 |
| 只有播放列表文本的计划 | 本轮补齐 | 资源代理首请求直接回文本（相对地址按 Go NativeURL 规则解析后改写），详情页「原生版暂不支持这类播放」的限制已删除 |
| 失败无错误态 | 本轮补齐 | item 失败/超时都进失败状态并透出原文（见播放页表） |
| 卡顿/403 恢复 | 本轮补齐 | 对齐 Flutter PlaybackRecovery：预算 6 次尝试 / 3 次取址，退避 0.8/1.5/2.5/4/6s；先重新取地址、再切备用线路（换画质变体）、最后按症状报错（画面长时间没有进度/视频提前结束/视频打开失败/切集后没有开始播放 + 在线/本地后缀文案，与 Flutter 一致）；位置 20 秒冻结看门狗、提前结束识别（计划时长对比）已补；原有三路即时自愈（外部暂停恢复、卡顿通知重播、音频中断续播）保留 |
| 切集看门狗 | 本轮补齐（等效） | Flutter 是切集 8 秒无开始即恢复；原生以 30 秒加载超时 + swap_no_start 归因实现，阈值不同但路径等价（AVPlayer 首帧判定比 mpv 慢，8 秒误杀率高） |
| 打开失败直连兜底 | 修复轮 4 补齐 | 代理打开失败先绕开代理 AVURLAsset+headers 直连一档，再进恢复预算；两次错误合并呈现 |
| 播放诊断深度 | 修复轮 4 补齐 | 日记记播放计划摘要、代理每个子请求的类型/状态/改写构成、失败时 NSError 全量（脱敏）与 errorLog/accessLog；详见「修复轮 4」章节 |

### 首页 / 搜索 / 详情 / 历史 / 资源

| 条目 | 状态 | 说明 |
|---|---|---|
| 首页分类+列表 | 已对齐 | 站源模式 categories/catalogPage、分页、warning 透出；修复轮 15（UI-1/F1/F4）：首页改自绘紧凑头（隐藏系统导航栏，标题与玻璃圆钮同行）、封面改自建缓存加载器（降采样+淡入+预取）、分页触发提前到距尾 6 条、格子标题预留两行行高 |
| 搜索 | 已对齐 | ModuleProvider.search、最近搜索（20 条）、分页加载 |
| 详情页 | 已对齐 | 封面回落合并、30 集分组（默认续播组）、底部胶囊（下载选集开关 + 继续播放/重播/播放·第 N 集）、下载模式点集入队；修复轮 3：push 时隐藏底部 tab bar（全屏呈现，消除胶囊与 tab bar 双层叠加）；错误卡改可折叠（默认首个失败原因，展开看全文，原文不删）；修复轮 15（G2/F1）：底部双胶囊并入 GlassEffectContainer 成组、头部封面改自建缓存加载器 |
| 详情播放 | 本轮补齐 | 播放列表文本型可播；变体保留；取址错误原文透出 |
| 历史（站源） | 已对齐 | 搜索 + 来源筛选 + 今天/昨天/更早海报网格（2:3），点条目进详情按集号续播；修复轮 15（G3/F1）：来源标签改玻璃胶囊、海报改自建缓存加载器 |
| 历史（文件） | 已对齐 | 分段切换，按定位符重新取址续播；本轮给文件会话补了恢复取址（地址过期可自愈） |
| 资源（模块管理） | 已对齐 | URL 装包、启用/停用/设当前/卸载、示例模块；不内置任何站源模块 |
| 文件源管理与浏览 | 已对齐（云盘点播黑屏已修；1.9 真机移动云盘仍白屏，修复轮 16 已封浏览页空白点，待真机验） | WebDAV/HTTP/FTP/天翼/移动/夸克（轮 11 纳入），增删改、浏览、下载、播放；1.7 云盘修复：移动云盘点开视频黑屏＋界面无响应的根因不在取链（路由/签名/取址与老版逐项一致、取链全异步带超时），在播放层失败闭环四断点——恢复预算被 readyToPlay 无条件清零致「能开不能播」无限循环到不了失败页、普通打开失败从不换软件内核、MP4 结构探针无字节上限且从不取消可整文件灌入内存、加载遮罩无返回出口；已修（预算改真播成功才清零、系统内核耗尽先换软件内核再试、探针加上限与统一取消登记、加载遮罩加常驻「返回」），详见「修复轮 13＋云盘修复」章节；夸克链复核无特有断点，引擎层修复同样生效；1.8 修复轮 14（H8/H9）：FTP 建连加 20 秒看门狗、数据读取加 25 秒空闲超时，主机不可达/服务器半开时不再无限转圈或永久挂起（已修，待真机验）；1.10 修复轮 16：移动云盘点播全链复查——取链/列目录与 Dart 原版逐项一致、引擎失败闭环无静默点，空白点在浏览页呈现层（加载态无文案且无总超时、Group 在 entries/errorText 双空时渲染为空、点播取链零反馈、播放盖 if let 无 else），已封死（加载文案 + load 30 秒总超时落带原因错误态、Group 兜底分支、play 点按即出「正在打开」行并禁重复点按、三处播放盖补 else 错误页；FileNetwork 取消错误原样透出以区分超时），待真机验 |

### 模块运行时（与 Go 核心对齐）

| 条目 | 状态 | 说明 |
|---|---|---|
| 实例模型 | 本轮补齐 | Go 最多 4 实例并行：已实现 ModuleRuntimePool（上限 4、惰性建、空闲复用、满员排队）；cache/票据/日志/exclusive 锁改为 provider 级共享，与 Go jsProvider 结构一致；首页+详情可真并发 |
| 调用超时中断 | 修复轮 15 已补宿主侧兜底 | Go 有 moduleCallTimeout 60s + goja Interrupt；JSContext 无公开的脚本中断 API，真正卡在 JS 死循环里的一拍无法强杀。修复轮 15（H2）：调用与 60 秒计时/取消竞速，超时或取消即把该运行时退役隔离（不回池、建新实例接替）并抛「模块响应超时，请重试」，后续调用不受卡死上下文影响；排队等待同带超时与取消摘除 |
| host.fetch blocked 判定 | 本轮补齐 | 按 Go catalogResponseBlockReason 实现（Cloudflare 拦截页/Cf-Mitigated challenge/_cf_chl_opt/Just a moment），错误文案走 catalogResponseError 格式；anyStatus/acceptStatus 的可接受判定同步对齐 |
| host.fetch 传输韧性 | 修复轮 3 补齐 | 传输变体阶梯（标准 → 临时会话新连接 → 临时会话 + TLS 最高 1.2），只对握手/连接级失败换变体重试、成功变体按主机记住；失败文案带 NSURLError 错误码。背景与证据链见上「修复轮 3」章节：端点网关黑洞无 ALPN 的 ClientHello、真机 -1200 为间歇性（边缘节点容忍度不一致），Go 靠 ALPN 恒开 + 整链重试绕开 |
| host.fetchText 多候选 | 本轮补齐 | 按 Go fetchProviderRequest：候选去重、多候选单试 5 秒、单候选 2 次重试（退避=尝试序号秒数、超时 12 秒）、拦截/4xx（408 除外）弃候选、全败文案「已尝试 N 个域名」 |
| host.fetchPlaylist | 本轮补齐 | 校验对齐 Go fetchMediaPlaylist：恰好 200、拦截判定、4MB 上限、#EXTM3U 校验（PlaylistError 文案） |
| prepareWebMedia/finishMedia | 本轮补齐 | 拉列表失败的错误原文透出（原先吞成「拉取播放列表失败」）；说明：Go 的 fetchMediaPlaylist 本身单地址直拉、无域名轮换，轮换只在文本抓取路径，已在 fetchText 对齐 |
| parseHtml | 本轮收窄 | 本轮补：重复属性后胜（对齐 moduleHTMLTree 的 map 覆盖）、表格隐含 tbody/tr 包装、自动闭合改作用域向上查找（li/dt/dd/td/th/tr/tbody/option/optgroup/a/button/标题/p）；仍缺（解析器实现差异）：foster parenting（表格内外文本搬移）、完整 HTML5 实体表（现为常用子集 + 数字引用）、svg/math 外部内容、adoption agency（a/formatting 元素的复杂重组）——纯 JS 子集解析器与 x/net/html 的完整 HTML5 树构建算法在这几处无法等价，畸形页面树形可能有出入 |
| reserve 限流体系 | 已对齐（语义等价） | Go 是限流票据 + 主机退避表；原生只发号 + fetch 一次性消费，对模块可观察语义等价，限流/退避本身未移植（模块感知不到差异） |
| preferredSite/catalogContext/isKnown | 已对齐 | 返回值与新装 Go 一致（空 / {more:false, background:false} / false） |
| gzip/gunzip、aesGcm、ecdh、hkdf | 已对齐 | 修复轮 1 已补齐（gzip 输出 stored 块、合法不压缩；gunzip 完整 inflate，上限 20MB） |

### 下载

| 条目 | 状态 | 说明 |
|---|---|---|
| 状态机 | 本轮补齐 | queued 等待下载 / downloading 正在下载 / converting 正在处理 / paused 已暂停 / failed 下载失败 / completed 已下载，文案逐项对齐 Flutter models.dart；Flutter 的 removing 是取消中的瞬态，原生删除为本地同步操作，无此态 |
| 暂停/继续 | 本轮补齐 | 单个 + 全部暂停/全部继续；HLS 继续时跳过已落盘分片（分片改原子写，半截不算完成）；普通文件暂停后重下；FTP 暂停在当前文件传完后生效 |
| HLS 存储形态 | 本轮补齐 | 对齐 Flutter/Go 单文件：下载完进入 converting，用 AVAssetExportSession 直通导出 media.mp4 后删分片；个别编码直通导出失败时保留分片形式，原因写进任务 note 在下载页透出 |
| 「合并」页签 | 已对齐（功能吸收） | Flutter 该页签是手动合并入口；原生改为下载完成自动合并，功能已吸收，不单设页签 |
| 本地播放失败回退 | 本轮补齐 | 本地任务播放失败可「改为在线播放」（站源重新取址/文件源重新 target），恢复取址同路 |

### 我的 / 设置

| 条目 | 状态 | 说明 |
|---|---|---|
| 「自动连播」开关 | 本轮撤除 | Flutter 设置页无此条目（只有 PlaybackPreferences.autoAdvance 字段与播放逻辑）：已撤掉我的页里的开关与入口副标题，字段、默认值（开）与连播行为保持 Flutter 原样 |
| 播放设置组 | 本轮补齐 | 在原有（默认倍速/默认静音/跳过片头片尾/保持常亮/记录历史）基础上补：双击快进快退、滑动调节亮度音量、滑动切换集数、显示时钟、显示网速、自动画中画、长按倍速、默认画面比例——键名与默认值与 PlaybackPreferences 一致（唯一例外：自动画中画默认值，修复轮 12 用户拍板改开，Flutter 为关） |
| 外观/弹幕/下载/存储/代理/诊断分组 | 本轮补齐（1.3） | 六组子页全部落地，逐项见下表；「我的」页改为与原版同序的玻璃入口卡列。弹幕事实先说清：Flutter 版弹幕只对内置站源可用（danmakuSupported 查内置 SourceSite 注册表），JS 模块源在 Flutter 版同样没有弹幕数据；原生按同一协议备好设置与渲染管线，模块在 manifest 声明 danmaku 能力且返回数据时才渲染 |

#### 六组逐项对照（1.3）

| 组 / 条目 | 状态 | 说明 |
|---|---|---|
| 外观 · 主题模式（浅/深/跟随系统） | 已实现并生效 | preferredColorScheme 全局生效 |
| 外观 · 主题色板（7 个种子色） | 已实现并生效（近似） | 种子色作用于全局 tint 与页面渐变底；iOS 无 Material 动态配色生成，不生成整套色阶 |
| 外观 · 纯黑深色模式 | 部分生效 | 深色时窗口底色压纯黑；系统列表等容器底色由 iOS 决定，无法全量接管 |
| 外观 · 跟随系统取色 | 做不到（与原版一致） | iOS 无系统取色 API，Flutter 在 iOS 上同样 systemColorAvailable=false：开关禁用 + 原版文案 |
| 外观 · 底栏显示历史 | 已实现并生效 | 关闭后历史页签消失，「我的」页补观看记录入口（原版语义） |
| 外观 · 封面模糊（按钮/全部界面/开屏模式/眼睛按钮） | 已实现并生效 | 首页/搜索为探索面、其余界面受「模糊所有界面」控制；「仅限制级」按模块 manifest 的 adult 声明判定；首页工具栏眼睛按钮切换会话模式 |
| 外观 · 界面模式（自动/电视/手机/平板） | 仅偏好落盘 | 原生单一布局，无结构差异可切换；键名与默认值与原版一致 |
| 弹幕 · 全部偏好（开关/字号/颜色/透明度/加粗/描边/阴影/显示区域/速度/合并/屏蔽词） | 已实现并生效 | 落盘 danmaku.json（旧版 playback 偏好可种子迁移）；屏蔽词按原版 normalizedSearchText 归一匹配；合并按时间窗计数；改动即时作用于正在显示的弹幕（屏蔽词/合并改动触发重过滤） |
| 弹幕 · 渲染层 | 已实现并生效（有数据源时） | danmakuIds → danmaku 分页拉取（单集上限 40 页），TimelineView 滚动渲染，轨道数由显示区域决定；描边为偏移叠字近似，与原版描边算法不完全等价 |
| 弹幕 · 数据源 | 待数据源（与原版同界） | 仅模块 manifest 声明 danmaku 能力且模块返回数据时显示；Flutter 版弹幕只对内置站源可用、模块源无弹幕数据，原生不内置站源模块，故现装模块通常无弹幕——管线与设置已按原版备好，不摆假开关 |
| 下载 · 默认画质 / 默认包含 VIP 集 | 已实现并生效 | 画质按「精确档 → 不高于目标的最高档 → 最低档」选变体；VIP 集（章节 raw 标记 vip）在详情页下载模式下未开偏好时不入队并提示 |
| 下载 · 同时下载数量（1–6） | 已实现并生效 | 下载管理器并发泵按上限调度 |
| 下载 · 按站源分类保存 | 已实现并生效 | 任务按模块 id 分子目录（sourceGroup 落盘，老任务平铺兼容） |
| 下载 · 仅 Wi-Fi 下载 | 已实现并生效（原生补充条目） | 原版无此条，用户点名要：Wi-Fi 不可用时任务等待、蜂窝下 per-request 禁止蜂窝；FTP 浏览连接同样受限 |
| 下载 · 前台提示文案 | 已实现并生效 | iOS 组内提示与原版一致（保持前台、回前台继续） |
| 存储 · 用量统计（已用/剩余/文件数 + 下载/模块/缓存/其他分项） | 已实现并生效 | 真实遍历数据目录、下载目录与系统缓存目录统计 |
| 存储 · 当前下载目录（复制路径） | 已实现并生效 | 点按复制到剪贴板 |
| 存储 · 下载位置（应用内部 / 文件 App 可见目录）+ 迁移 | 已实现并生效 | 切换先暂停下载、整目录迁移后清理旧目录；文档目录经 UIFileSharingEnabled 在文件 App 可见 |
| 存储 · 清理缓存 | 已实现并生效 | 清 URLCache 与系统缓存目录 |
| 存储 · 删除全部数据 | 已实现并生效（近似） | 清空数据与下载目录内容；iOS 不能自杀进程，结尾提示用户划掉重开（原版 iOS 同为提示收尾）；1.8 修复轮 14（H1）修删除范围：自定义下载位置时只清 downloads 子目录本身，不再向上删用户自选文件夹里的其他文件（已修，待真机验） |
| 代理 · 连接方式（自动/直连/手动）+ 地址编辑 | 已实现并生效 | 经 connectionProxyDictionary 作用于模块运行时会话、文件源会话、播放资源代理会话与下载会话；auto 不动系统代理；地址无效时诊断文案提示并按直连处理 |
| 代理 · 按站源单独代理 | 已实现并生效（键适配） | 原版按内置站源分组键控，原生无内置站源，改为按模块 id 键控（follow/auto/direct/manual） |
| 代理 · 作用范围差异 | 部分生效 | 直链下载走共享 delegate 会话，只吃全局代理；HLS 下载与播放/取流走按模块会话，吃单独代理 |
| 诊断 · 版本号 / 迁移状态 / 模块状态 / 下载状态 | 已实现并生效 | 均读真实数据（Bundle 版本、Migration 报告、模块与任务计数） |
| 诊断 · 播放调试日记 | 已实现并生效 | 内存环形日志（上限 500 条，格式 [HH:mm:ss.S]）；模块运行时日志与播放失败自动写入；失败行标红，可复制全部/导出/清空 |
| 诊断 · 导出备份 / 恢复备份 | 已实现并生效 | zip 备份数据目录（不含 downloads 视频），清单 lvguo-backup.json 校验 + 路径穿越防护；恢复后提示重启生效 |

### 文件源协议细节

| 条目 | 状态 | 说明 |
|---|---|---|
| FTP PASV 0.0.0.0 | 本轮补齐 | PASV 回 0.0.0.0（或 0. 开头不可路由地址）时回退控制连接的服务器地址 |
| 移动 calSign 令牌解析 | 本轮补齐 | _account 对齐 Dart：base64 解码后以 allowMalformed 语义拆分（非 UTF-8 分段以替换字符继续），不再整串放弃 |
| 移动 success 判定 | 本轮补齐 | 对齐 Dart `success == true` 严格判定：按 CFBoolean 类型区分，JSON 数字 1 不再被误判为 true |

### 数据迁移

| 条目 | 状态 | 说明 |
|---|---|---|
| 首次启动迁移 | 已对齐 | 只读旧 Flutter 容器（模块/历史/设置/文件源与进度），合并语义、成功才写标记、幂等；真机首测部分成功（模块 2、历史 25），完整性仍待真机终验；1.8 修复轮 14（M27/M32）：模块迁移改逐个记错续搬（一颗坏模块不再堵死全部）、存储文件解析失败记 error 且不写迁移标记（不再按成功结案）、summary 带错误条数供诊断页展示（已修，待真机验） |

## 数据存储格式

全部数据在 App 容器 `Application Support/LvguoNative/` 下：

```
LvguoNative/
  library.json                 模块库索引：{"current": "<id>", "disabled": ["<id>", …]}
  modules/<id>/manifest.json   模块清单（原文）
  modules/<id>/main.js         模块脚本（原文）
  module-state/module-<id>-<name>   host.loadState/saveState 的持久化值（原文字符串）
  file-sources.json            文件源数组（字段与 Flutter FileSource.toJson 一致）
  file-progress.json           文件播放进度
  history.json                 站源观看历史（WatchEntry 同构，cap 300）
  settings.json                播放设置（PlaybackPreferences 同键名）
  recent-searches.json         搜索历史词（最多 20）
  downloads.json + downloads/<id>/   下载任务与文件（HLS 合并后为 media.mp4 单文件）
  screenshots/                 播放截图
```

模块内存缓存（cacheGet/cacheSet）不落盘，与 Go 版一致。

### 首次启动数据迁移（`Data/Migration.swift`）

覆盖安装保留容器是前提——同包名、同签名，工程里不要加任何改变容器
身份的设置。迁移在任何 Store 读盘之前执行：只读旧数据、只写原生
目录，合并语义（已有不覆盖、历史按时间取新），全部成功后写
`migration-v1.json` 标记保证幂等；任一子项失败不写标记、下次启动
重试，且不改动旧数据。来源与依据见代码注释（旧 Go 核心数据目录、
store/users/<active>/、SharedPreferences 的 flutter.* 键）。

## CI

`.github/workflows/build-ios.yml`（仅 native-rewrite 分支）：macOS 构建机
选最新 Xcode，运行 `ios-native/ci-build.sh` 无签名构建，产物为未签名 IPA
（artifact 下载）。
