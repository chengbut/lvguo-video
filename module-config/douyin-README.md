# 抖音短剧源（douyin）1.0.2

绿果模块：对齐抖音官方网页接口的短剧源。

## 功能
- 分类浏览：推荐（精选小剧场）/ 热播榜 / 热搜 / 12 个短剧题材，推荐流与双榜单（douyin-hot、douyin-hotsearch）
- 搜索齐全：整剧（aweme_series）+ 综合合集卡 + 视频单集反推三通道聚合去重、真分页、联想扩词、分享链/ID 直达；搜索需登录抖音账号（官方限制），未登录明确提示并熔断不硬撞
- 详情分集：series 主路 + mix 合集兜底，分集 cursor 拉全，多季，付费/锁集标识；chapter 带剧名/总集数/封面/简介
- 画质顶级：bit_rate 全档位透传 officialTiers，默认官方最高档（同档取最大码率），弃 dash 无声档与 ByteVC2 档，优先 play 重定向地址，备用 CDN 归并 backupUrls
- 账号登录：宿主 WebView 打开抖音官方登录页，cookie 全量落盘（capabilities 声明 cookieExport）；备路验证码、Cookie 导入；会话保活、掉线恢复、权益刷新后立即重取（详情缓存键带 entitlementAt，解锁后不吃旧锁状态）；随官方升级适配（版本参数表/端点候选）
- 付费集：按账号官方权益播放，已购/广告解锁集正常取最高档；未解锁集结构化提示解锁方式并透传剧名/集号/总集数/封面/简介与官方解锁按钮文案（unlock.btnText），供宿主同剧换源/官方解锁入口，不绕过
- 弹幕、源保护：限速、风控熔断停扇出、播放永不熔断、业务拒绝不扇出

## 包信息
- version: 1.0.2
- sha256: 5254a68bfae54145d0de9bdc6b93f68bca98ba384862ee6695fd3ceeadd1f185
- size: 71371 bytes
- zip 结构: douyin/main.js + douyin/manifest.json（单层目录）

## 未验项
- 登录态真实搜索条数/画质梯队/付费字段命名需真机登录后验证（匿名实测搜索被官方 2483 拦）
- 宿主需提供 WebView 登录 cookie 全量导出桥（iOS/Android 宿主线已排）
