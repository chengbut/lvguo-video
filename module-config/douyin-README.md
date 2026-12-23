# 抖音短剧源（douyin）1.0.17

绿果模块：对齐抖音官方网页接口的短剧源。

## 功能
- 分类浏览：推荐（精选小剧场）/ 热播榜 / 热搜 / 12 个短剧题材，推荐流与双榜单（douyin-hot、douyin-hotsearch）
- 搜索齐全：整剧（aweme_series）+ 综合合集卡 + 视频单集反推三通道聚合去重、真分页、联想扩词、分享链/ID 直达；搜索需登录抖音账号（官方限制），未登录明确提示并熔断不硬撞
- 详情分集：series 主路 + mix 合集兜底，分集 cursor 拉全，多季，付费/锁集标识；chapter 带剧名/总集数/封面/简介
- 画质顶级：bit_rate 全档位透传 officialTiers，默认官方最高档（同档取最大码率），弃 dash 无声档与 ByteVC2 档，优先 play 重定向地址，备用 CDN 归并 backupUrls
- 账号登录：宿主 WebView 打开抖音官方登录页，cookie 全量落盘（capabilities 声明 cookieExport）；备路验证码、Cookie 导入；会话保活、掉线恢复、权益刷新后立即重取（详情缓存键带 entitlementAt，解锁后不吃旧锁状态）；随官方升级适配（版本参数表/端点候选）
- 付费集：按账号官方权益播放，已购/广告解锁集正常取最高档；未解锁集结构化提示解锁方式并透传剧名/集号/总集数/封面/简介与官方解锁按钮文案（unlock.btnText），供宿主同剧换源/官方解锁入口，不绕过
- 历史同步（1.0.4）：登录后云端观看历史 history/read 拉取与本机合并（收藏短剧/合集补齐），宿主 pushHistory 推回限速写 history/write，播放进度静默上报；未登录/云端失败回落本机不报错；manifest 声明 history 能力
- 发码修复（1.0.3）：系统繁忙时回首页刷新 csrf、换候选参数退避重试（限 2 次）；失败不设已发送冷却、不误报「验证码已发送」，官方文案如实透传；验证码错误/4031 等业务拒绝不重试不扇出
- 搜索方案对齐（1.0.7）：series拿到≥20条且标题命中跳过另两通道早退（翻页补拉结果不丢），page1按keyword+登录桶缓存fresh5分钟/stale24h（失败回stale不报错），扩词门槛收紧（<3条或无命中且<5条才扩），ttwid注册纳入deadline+5分钟负缓存，搜索限速1200ms不动、总预算9s、联想1.8s；风控熔断停扇出不变
- 详情/播放提速（1.0.9）：分集先行、剧信息能从首集拿到跳过 series/detail 串行一跳，详情 stale 先上屏 30 分钟，chapter 梯子瘦身减详情 JSON，详情预算 8s/resolve 预算 7s，内嵌梯子新鲜窗 60 分钟首播零请求，付费门控不变
- 弹幕、源保护：限速、风控熔断停扇出、播放永不熔断、业务拒绝不扇出

## 包信息
- version: 1.0.17
- sha256: 8c100e4b65df7921d8f262f1158d1dea93c9bab2cfb81ccf759bdb04e3bc3c0a
- size: 121569 bytes
- zip 结构: douyin/main.js + douyin/manifest.json（单层目录）

## 未验项
- 登录态真实搜索条数/画质梯队/付费字段命名需真机登录后验证（匿名实测搜索被官方 2483 拦）
- 宿主需提供 WebView 登录 cookie 全量导出桥（iOS/Android 宿主线已排）

- 封面修复（1.0.7）：官方 cover_url 为对象 {uri,url_list}，正确取 url_list[0]（此前 String(object)="[object Object]" 致网格全灰）；poster/thumbnail 别名双写，coverReferer/coverHeaders 透传 Referer https://www.douyin.com/（实测图床无防盗链，无头也 200）

- 推荐流/首开提速（1.0.8）：推荐流与目录共用页缓存（此前 recommendations 零缓存，每次滑动打网络）+去重不足10条同调用补拉；目录/榜单 stale 先上屏（15分钟窗口零请求回缓存）+ warmup 预热推荐首屏与身份；feed 条目带当前集 chapter/previewChapter 与瘦身内嵌梯子（前4档/每档2URL），resolveMedia 可直用免先 detail 拉全集，drama 形态亦认；needsExtraMetadata=false 防宿主逐条补抓详情；封面 url_list 小图优先；首屏预算 15s→8s、单请求超时封顶 5s；ttwid 注册总封顶 3.5s/单候选 2.5s。

- 会话互踢防护（1.0.11）：探活 5 分钟→6 小时（force 下限 30 分钟、manual 手动绕过），资料/权益/历史同步节流；明确掉线首次保留会话、间隔 10 分钟二次确认才清，不 GET 首页吸收轮换、不自动重登；已登录拒绝短信发码/验码重登（relogin 显式才行），同会话重复 pullSession 零请求；匿名 ttwid/msToken/s_v_web_id/UIFID 不混入登录会话；登录态冻结设备身份（不注册新 ttwid、不自造 msToken/verifyFp/webid、响应不覆盖 ttwid/s_v_web_id、不切换环境候选）；history/write 单次上限 20→5、同集 24h 去重、进度上报 10 分钟节流。

- 追剧功能（1.0.12）：followList 官方收藏短剧/合集与本机追剧合并（未登录本机可用、logout 不清）；follow/unfollow 写官方收藏接口候选（series/collect、mix/collect、series/cancel/collect/multi 兜底，业务拒绝不扇出、失败 pendingSync 本机落盘下轮补推不报错）；新集标记 latestEpisode/hasUpdate/newEpisodeCount/updateBadge，followSeen 清角标；取消墓碑同步不复活；自动同步 30 分钟节流、同状态重复零请求防互踢；manifest 声明 follow/favorites 能力与 followSyncEntry=followList。

- 短视频模式（1.0.14）：manifest 声明 shortVideoMode 能力 + settings 开关项 shortVideoMode（默认关，打开首页固定推荐流）；feed 条目带 author/authorSecUid/authorUid/authorAvatar/caption/音乐/评论计数与 followingAuthor 状态（点赞/收藏/分享已于1.0.14删除）；accountEntry shortComments（半屏评论分页+楼中楼）/shortCommentPost/followAuthor/authorProfile（封面/头像/获赞/关注/粉丝/简介/抖音号+作品网格分页）走官方接口候选多路，写动作 800ms 节流防互踢、业务拒绝不扇出、失败不抛错，未登录只读（写回 needLogin 零请求），宿主只呈现双端一致。

- 短剧/短视频严格区分（1.0.14）：短剧目录/搜索/推荐只回 series/mix 整剧（contentType=drama），短视频模式 recommendations('shortVideo')/shortVideoFeed/catalogPage shortVideo 走 tab/feed 只回单 aweme（contentType=shortVideo、showEpisodeBar=false）；删除点赞/收藏/分享动作及计数状态，头像 authorAvatar/avatar 双写；关注保留，新增 myProfile/followingList/followerList/unfollowAuthor。

- 首页官方推荐+评论好使（1.0.15）：短剧首页 module/feed 小剧场精选（tag_id=300214）官方推荐优先、短视频 tab/feed 补官方 raw_data 等参数；refresh_index 从1递增、pull_type 首拉0后续2；目录/推荐/榜单缓存登录分桶（dy-cat3）；catalogPage({refresh:true})/recommendations cursor.refresh 绕缓存换批 + seen 去重补拉，首屏不重复、不洗牌保持官方顺序；首屏<5条热榜/tag补齐（官方在前）；过滤广告/直播卡；warmup 预热短剧+短视频首屏；返回 recommendSource/personalized/refreshIndex、条目 recommendRank。评论：字段补齐（头像/昵称/相对时间/IP/点赞数/回复数/图片/表情/嵌套回复）；comment/list 官方参数 insert_ids/rcFT；分页去重、cursor不前进停；缓存 fresh60s/stale10分钟 + prefetchShortComments 预取首屏（宿主进详情/刷到条目时调用，打开评论零等待）；风控 verify 冷却5分钟不扇出回stale、频控冷却2分钟、未登录明确提示；发表 enterFrom 区分 recommend/video_detail、成功回正式评论 item、业务拒绝透传官方文案、连点3秒去重。

- 审计修复（1.0.16，device-unverified）：三份静态审计有代码证据的问题。取流认集（内嵌不借预览集、整剧分享页不用正则捞集、无ID节点不放行）、残缺分集只短缓存60秒、付费门控移到取流缓存之前且缓存分账号加代次（登出/换号失效）、preview_only等试看字段判锁而付费剧免费集不误锁、过期地址剔除不缓存。账号层接入核心熔断：历史推送数尝试次数且首个拒绝即停、追剧补推指数退避加永久拒绝长退避、同步空/失败都记账、发码验码风控冷却落盘（不误报已发送）、探活失败也算探过、非200不吸收轮换、导入/重登从空jar起步并清账号残留、评论冷却落盘带账号、写操作必须200+JSON+业务码0才算成功。推荐换批号进游标翻页连续、缓存和游标分账号、短视频不再用小剧场兜底（堵短剧交叉缝）、补拉失败回已有条目、seen保留最近500。画质瘦身前按短边保每档最优、无宽高不假标最高档、字符串码率与bytevc1认全、弹幕独立熔断。本地mock 40场景改前4过改后40过，仿真不等于真机。

## 1.0.16 未验项
- device-unverified：没打任何真实网络请求。真机需验：非首集播放认集、付费剧免费集与锁集提示、推荐刷新翻页连续、短视频流纯净度、评论发表与冷却、追剧/历史同步、登录保活不互踢。
- 短视频 mix_info 误杀（普通视频进合集被丢）、广告/直播字段覆盖、mobile路线存废、分集cursor口径等依赖真实样本，本轮没按猜测改，见 REPORT.md。

- 画质补全（1.0.17，device-unverified）：弱网档不再整档丢——低于正常最低档的 adapt_lowest/adapt_lower 作兜底档保留（weakNetwork 标注），同档弱网作该档最后备线，高于正常最高档的弱网不进梯子避免默认播低码率冒充最高档；内嵌梯子瘦身 bit_rate/dynamic_video_list/bitRateList 三表合池，选档先保证每档有代表（含最低档）再补第二编码，上限 10 条；entry 宽高/quality/definition 兜底认档。dash 无声档与 ByteVC2 档仍弃（宿主无声/解码风险，1.0.16 口径不变）。本地 mock 画质场景改前 3/9、改后 9/9，回归 40/40；官方活体档位本轮匿名请求被官方 blocked 未实测到，登录态档位待真机验。
