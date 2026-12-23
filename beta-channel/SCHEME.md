# 绿果内测通道方案（按账号推送更新包）

2026-12-22，开发者。老板原话：「想搞一个关于绿果内测的，根据账号推送更新包。」
状态：方案 + 服务端参考实现 + 本地实测已完成；服务端 v14 已由
大主管部署 Altare、管理开关只给老板账号开内测（2026-12-22）。
**2026-12-23 口径变更（取代 2026-12-22「接受公开内测」）：
关公开内测 manifest 直链，账号隔离，只老板账号经 lvguo-sync
签名短期链接下发；stable 不受影响。** 开发者侧已改
`ci/beta-packages.sh` 恒 draft（先转 draft 再打包）关 GitHub
公开源头；Enzonic 镜像 manifest 摘 beta 键、`/files/*-beta*`
未登录拦截、lvguo-sync beta 包改私有存储流式下发，属大主管侧
部署，须部署后读回验证（见同目录
`CLOSE-PUBLIC-BETA-20261223.md`）。

## 现状（2026-12-22 实测）

- 账号系统：Altare 上的 lvguo-sync（`/health` ok）。客户端 iOS
  `OwnAccount.swift`、安卓 `LvguoSync.kt` 均以 Bearer token 调
  `/auth/login|register`（邀请码注册）、`/sync/pull|push`、
  `/device-heartbeat`。三端共用一个账号（一端登录三端生效）。
- 更新源：Enzonic 镜像 `frosty-canyon-node.enzonic.dev/manifest`
  公开无鉴权，三端稳定名 `lvguo-ios-latest.ipa` /
  `lvguo-android-latest.apk` / `lvguo-tv-latest.apk`（当前
  iOS build 234、安卓 v2.9.60、TV tv-v1.0.91）。
  iOS 判新认 `altstore-source.json` / `altstore-source-cn.json`
  的 buildVersion，镜像只供全量包直链（size 对上才挂）；
  安卓/TV 判新认 GitHub Releases tag + Enzonic manifest，
  TV 只跟 `tv-v*`、手机忽略 `tv-v*`。
- 结论：现有更新链全是公开静态文件，没有「按账号」的概念；
  内测分发必须新增一个带鉴权的下发点，唯一现成的是 lvguo-sync。

## 设计

### 1. 账号内测标记

- 账号记录新增可选字段 `"beta": true|false`，缺失 = 非内测。
  不动 data.json 结构、不做迁移，旧客户端忽略未知字段，
  正式用户零影响。判据 fail-closed：仅严格 `true` 算内测。
- 管理接口（复用现有 admin 鉴权，密钥不进正文/仓库）：
  `POST /admin/accounts/<username>/beta`，body `{"beta": true}`。
  绿果管理空间账号页加「内测」开关调此接口（主账号同步实现，
  接口契约即本条 + 账号列表响应带 `beta` 字段）。
- 三端共用账号 ⇒ 一处开关、三端同时进内测；若以后要分端内测，
  再扩 `betaPlatforms: ["ios"]`，第一版不做。

### 2. 包与 manifest 分通道

- 正式通道零改动：Enzonic manifest、AltStore 双源、GitHub
  Releases 照旧，正式用户更新不受影响。
- 内测包**不进** GitHub Release（公开仓资产人人可下）、
  **不进** Enzonic 公开 manifest、**不进**公开 altstore 源
  （谁加源谁就能装）。内测包只放 lvguo-sync 宿主机私有目录
  `beta/<platform>/<file>`，经签名接口下发（见 §5）。
  来源：CI artifact（retention 3 天）或构建后由主账号上传。
- 内测清单接口（新增，参考实现 `beta_channel.py`）：
  `GET /update/manifest?platform=ios|android|tv`
  可选 `Authorization: Bearer <绿果账号 token>`。
  - 内测账号：`channel:"beta"`，`package` 为内测包
    （含短时签名 `downloadUrl` 与 `expiresAt`），
    另带 `beta` 与 `stable` 两条目。
  - 非内测/未登录/假 token：`channel:"stable"`，
    `package` 为正式包，响应中**不出现**任何内测包信息。
  - 生效包取正式/内测 build 较大者：正式版反超内测时，
    内测账号自动收到正式版，不会被旧内测包卡住。
  - `stable` 条目恒返回，供客户端「回滚正式版」入口。
- 服务端维护每平台一份内测包元数据（version/build/file/
  size/sha256），发布内测时更新；与正式 manifest 数据
  （Enzonic 同步结果或发布脚本写入）合并后调
  `select_manifest()`。

### 3. 客户端拉取口径（三端一致，逐端迭代）

- 登录后检查更新时带 token 调 `/update/manifest`；
  未登录只走现有正式链，不发账号信息。
- 接口超时/失败一律 fail-open 回现有正式检查，
  内测接口挂了不能挡正式更新。
- 内测包提示须带「内测版」标识 + build 号，与正式提示区分；
  忽略此版本/不再提醒沿用现有机制（按 sha256 记）。
- 下载后照旧校验 size + sha256 再安装，口径不变。

### 4. 版本号与回滚

- 内测与正式共用同一递增构建号计数器，不另开号段：
  iOS `CURRENT_PROJECT_VERSION`、安卓/TV `versionCode`
  （TV 在其偏移段内）每构建 +1，通道只是分发范围。
  好处：内测转正同一包直接放正式通道不重编；
  内测弃用后正式号跳过该号即可，正式用户无感。
  若内测另开大号段（如 90000+），正式版永远判不出更新，
  内测用户被困——禁止。
- 展示名带后缀：`2.7.0-beta.235` / `2.9.61-beta.458`，
  `versionName`/MARKETING_VERSION 可带，判新只认构建号。
- 回滚：客户端保留「回滚正式版」入口，用 manifest 的
  `stable` 条目显式安装正式包并明示降级。
  - iOS（SideStore 重签覆盖）：低 build 覆盖是否放行
    需真机实测；不放行则卸载重装，数据靠账号同步恢复，
    入口文案须提前说明。
  - 安卓/TV：系统安装器拦截降级（versionCode 更低），
    回滚 = 卸载后装正式版，本地数据丢失、靠同步恢复；
    文案明示，或等下一正式版 build 反超内测自然升级。
  - 自动检查永不提示降级，只有手动入口能回滚。

### 5. 防内测包链接外泄

| 渠道 | 鉴权下载 | 短时签名 | 结论 |
|---|---|---|---|
| lvguo-sync（Altare 自有服务） | 可（现有 token） | 可（HMAC 自签） | **内测下发走这里** |
| Enzonic 镜像 | 现 manifest/文件全公开，无鉴权层 | 无 | 只放正式包 |
| GitHub Release / AltStore 源 | 公开 | 无 | 只放正式包 |
| Netlify 等反代 | 需另建并保管密钥 | 需自建 | 不值得，lvguo-sync 已够 |

- 签名链接：`GET /update/download?platform=&file=&exp=&sig=`，
  sig = HMAC-SHA256(服务端私有 secret,
  `username|platform|file|exp`)，TTL 10 分钟，绑定账号：
  链接转发给别人，对方账号对不上签名、未登录直接 403。
  服务端验签后**流式返回文件**，禁止 302 到公开直链。
- 残余风险（明说）：内测用户本人仍可把下载到的包文件
  转发出去，任何分发方式都防不住。兜底：
  ① 服务端记下载日志（账号/时间/file sha256），外泄可追溯到人；
  ② 包内构建号 + 通道标识（关于页显示 beta build），
  外泄包可识别是哪一构建；
  ③ 按账号内嵌水印需逐账号重打包：安卓重打包破签名、
  iOS 破 manifest sha256 与差分包，第一版不做，
  若内测规模扩大再评估构建流水线注入。
- secret 只存服务端私有配置，绝不进仓库/聊天/回执。

## 最小落地（已完成部分）

- `beta-channel/beta_channel.py`：服务端参考实现
  （`is_beta` / `set_beta` / `sign_download` /
  `verify_download` / `select_manifest`，标准库 only，
  可直接并入 server.py，接入点注释在文件头）。
- `beta-channel/test_beta_channel.py`：本地 HTTP 实测
  （模拟 lvguo-sync 契约，造内测/非内测/异常字段/未登录
  四类身份）：内测拉到 beta build + 签名链接，非内测与
  未登录只拉 stable 且响应无 beta 键，签名串号/篡改/
  过期均 403，正式号反超自动回 stable，旧账号无 beta
  字段兼容。7/7 通过（2026-12-22）。

## 待主账号（上线前置）

1. server.py 并入 `beta_channel.py` + 两条路由
   （`/update/manifest`、`/update/download`）+
   admin 开关接口，部署 Altare；或给开发者服务端源码
   与合规部署通道，开发者施工（凭证不经仓库/聊天明文）。
2. 管理空间账号页加「内测」开关（调 admin 接口）。
3. 内测包上传通道：CI artifact → lvguo-sync `beta/` 目录
   的搬运方式（人工或脚本），及每平台内测元数据维护。
4. 部署后验收：造内测/非内测测试账号各一，实测两类
   manifest 差异与签名下载，证据回中继单。

## 三端客户端改造清单（服务端上线后，顺序）

1. iOS：`AppUpdate.swift` 登录态带 token 查
   `/update/manifest`，内测提示徽标 + 回滚入口；
   未登录/失败走现有 altstore 源链。真机验 SideStore
   降级覆盖口径。
2. 安卓：`UpdateChecker.kt` 同口径（versionCode 判新），
   `UpdateDownloader` 认签名链接域名白名单新增 lvguo-sync。
3. TV：与安卓同代码路径，UI 徽标适配 D-pad；
   回滚文案明示卸载重装。
每端独立发版、独立真机验，不捆绑；任一端未改时，
内测账号在该端只见正式版，不报错。

## 红线复核

不伪造签名、不绕 DRM；正式 manifest/源文件零改动；
data.json 只加可选字段、兼容旧客户端；admin 密钥与
签名 secret 不进正文/仓库。
