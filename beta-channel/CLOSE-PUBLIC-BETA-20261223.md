# 关公开内测 manifest 直链 — 实测证据（2026-12-23）

口径：关公开内测直链，账号隔离，只老板账号签名短期链接，
stable 不受影响。此口径取代 2026-12-22「接受公开内测、不摘桶」。

## 施工前实测（2026-12-23 10:13 CST，开发者云端虚拟机）

公开 Enzonic manifest `https://frosty-canyon-node.enzonic.dev/manifest`
仍暴露 beta 三包直链（未登录可读）：

- beta android `lvguo-android-beta.apk` 40,653,009 字节
- beta ios `lvguo-ios-beta.ipa` 16,410,038 字节
- beta tv `lvguo-tv-beta.apk` 63,400,136 字节
- 三个 `/files/*-beta*` 未登录 HEAD 均 200，Content-Length 与上一致
- GitHub `beta-235` 为公开 prerelease（draft=false），资产未登录可下

stable（同 manifest，施工前后须保持不变）：

- android v2.9.77 `lvguo-android-latest.apk` 40,685,767 字节
  sha256 `37d6d415e7618c59868a95aa85d7bee50f9c0f787c85f2af92764f5c7b19a533`
- tv tv-v1.0.93 `lvguo-tv-latest.apk` 63,432,897 字节
  sha256 `ef708fb7208952e7f817d45e66d7813da367fbb9fa85fe1b2e3cf50fd74f02f5`
- ios v2.7.0/242 `lvguo-ios-latest.ipa` 16,508,351 字节
  sha256 `9121212bf1601a57cdf96672b9ca071a5e775acf32d3234b433e1b7d1d69ed13`

账号隔离层（lvguo-sync，2026-12-23 实测）：

- 未登录与假 token 调
  `GET /update/manifest?platform=ios|android|tv` 三端均回
  `channel:"stable"`、`betaEntitled:false`，响应无 beta 键、
  无 beta 包信息。隔离判定成立。
- 注意：lvguo-sync 回的 stable 元数据仍是旧版
  （iOS 234 / 安卓 457 / TV 10092），落后镜像 stable
  （242 / 474 / 10094），大主管部署时须一并刷新登记；
  客户端正式更新走镜像/GitHub 链，不受此旧元数据挡。
- beta 构建（235/458/10093）已被 stable（242/474/10094）
  反超，老板账号按 select_manifest 口径应回 stable，
  关 beta 公开链不丢老板可装版本。
- 老板真实账号签名链接：开发者无老板 token，未实测，
  不冒充；本地参考实现单测 7/7 过（内测拉 beta+签名链接，
  非内测/未登录只 stable，串号/篡改/过期签名 403，
  stable 反超回 stable）。
- 客户端口径核对：安卓/iOS 只读公开 manifest 的
  `packages`（stable），beta 只走 lvguo-sync 账号端点且
  校验 `channel=beta && betaEntitled` 与
  `/update/download` 主机白名单。摘公开 beta 不伤客户端。

## 开发者侧已施工

- `ci/beta-packages.sh`：恒 draft。脚本一启动先把
  `beta-235` 转 draft（关 GitHub 公开源头，artifact 过期
  也不挡），打包后再次强制 `--draft=true`，永不 publish；
  `beta-packages.json` 登记改 `draft-prerelease`。
- `beta-channel/SCHEME.md`：口径变更落档。

## 待大主管侧部署（开发者无此通道）

镜像与 lvguo-sync 服务端源码/部署在大主管侧，须大主管：

1. Enzonic 镜像 syncOnce：manifest 不再输出 `beta` 键；
   `/files/lvguo-*-beta.*` 未登录返回 403/404 并清缓存文件；
   stable 三包同步逻辑零改动。
2. lvguo-sync：beta 包改私有目录存储，`/update/download`
   验签后流式返回，禁止 302 到公开直链；签名 TTL 短期
   （参考实现 10 分钟）、绑老板账号；刷新 stable 登记到
   242/474/10094。
3. 部署后读回：公开 manifest 无 beta 键、beta 文件未登录
   非 200、未登录/假 token 只 stable、老板账号签名链接
   可下且过期/串号 403、stable 三包大小哈希不变。

## 施工后读回（2026-12-23 10:14–10:22 CST）

- 提交 `667ecec` 已推 `chengbut/lvguo-video` native-rewrite，
  远程读回一致。Beta Packages workflow run `51226126555`
  completed/success。
- GitHub 公开源头已关：未登录
  `GET /repos/chengbut/lvguo-video/releases/tags/beta-235`
  返回 **404**（release 已转 draft，资产未登录不可下）。
- 镜像尚未关（须大主管部署）：02:21:02Z 一轮同步后
  manifest 仍含 `beta` 键，三 beta 文件未登录 HEAD 仍 200。
  即镜像 beta 桶不随 GitHub draft 自动摘除，syncOnce
  须改代码摘 beta 并清文件/拦 `/files/*-beta*`。
- stable 不受影响：同步后 manifest stable 三包版本/大小
  与施工前逐项一致（安卓 v2.9.77 40,685,767、
  TV tv-v1.0.93 63,432,897、iOS v2.7.0 16,508,351），
  三 stable 文件未登录 HEAD 200。
- lvguo-sync 未登录三端仍 `channel:"stable"`、
  `betaEntitled:false`、无 beta 键（stable 登记仍旧版，
  待大主管刷新）。
