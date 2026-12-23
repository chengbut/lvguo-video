# Enzonic 摘 beta + lvguo-sync 私有验签 + stable 刷新 — 部署交接单

2026-12-23 10:23 CST 开发者实测后出单。开发者侧无 Enzonic 镜像与
lvguo-sync 服务端源码/部署通道（本仓无镜像代码、本机无部署 CLI/凭证），
以下三步须大主管侧部署，部署后按验收命令读回。GitHub 公开源头开发者
已关（beta-235 转 draft，未登录 API 404，提交 667ecec/e72c6d7）。

## 现状实测（2026-12-23 10:23 CST，未登录）

- 镜像 manifest（manifest_updated_at 2026-12-23T02:21:02Z）仍含
  `beta` 键三包直链；三 beta 文件 HEAD 均 200：
  lvguo-android-beta.apk 40,653,009 / lvguo-ios-beta.ipa 16,410,038 /
  lvguo-tv-beta.apk 63,400,136。镜像不随 GitHub draft 自动摘除。
- stable 三包正常，部署前后须逐项不变：
  android v2.9.77 lvguo-android-latest.apk 40,685,767
  sha256 37d6d415e7618c59868a95aa85d7bee50f9c0f787c85f2af92764f5c7b19a533；
  tv tv-v1.0.93 lvguo-tv-latest.apk 63,432,897
  sha256 ef708fb7208952e7f817d45e66d7813da367fbb9fa85fe1b2e3cf50fd74f02f5；
  ios v2.7.0/242 lvguo-ios-latest.ipa 16,508,351
  sha256 9121212bf1601a57cdf96672b9ca071a5e775acf32d3234b433e1b7d1d69ed13。
- lvguo-sync 未登录/假 token 三端均 channel:"stable"、
  betaEntitled:false、无 beta 键——账号隔离判定成立。
  但其 stable 登记仍旧版（iOS 234 / 安卓 2.9.60 build 457 /
  TV 1.0.91 build 10092），且 downloadUrl 指向镜像 latest 文件
  却带旧 ?v= 哈希与旧 size，客户端 size 校验对不上，须刷新（步 3）。
- beta 构建 235/458/10093 已被 stable 242/474/10094 反超，
  老板账号按 select_manifest 应回 stable，摘公开链不丢可装版本。

## 步 1：Enzonic 镜像摘 beta（lvguo-mirror 服务）

1. syncOnce 不再同步 prerelease/draft 的 beta 资产
   （beta-235 三件 lvguo-{android,tv}-beta.apk、lvguo-ios-beta.ipa），
   manifest 输出删除顶层 `beta` 键；stable 同步逻辑零改动。
2. 删除镜像缓存中上述三 beta 文件；`/files/*-beta*` 路由
   未登录返回 404（或 403），不得再 200。
3. 重启/触发一轮 sync 后读回验收 A。

## 步 2：lvguo-sync beta 私有存储 + 验签流式下发

契约以本目录 `beta_channel.py` 为准（单测 test_beta_channel.py 7/7）：
1. beta 包只存服务端私有目录 `beta/<platform>/<file>`，
   不放任何公开静态目录；元数据登记沿用 beta-packages.json 形态。
2. `GET /update/download?platform=&file=&exp=&sig=`：
   先用现有会话校验得 username，再 verify_download()——
   sig = HMAC-SHA256(secret, "username|platform|file|exp")，
   TTL 600 秒，compare_digest 比对，过期/串号/篡改一律 403；
   通过后流式返回私有目录文件，禁止 302 到公开直链。
   secret 走服务端私有配置（环境变量/私有文件），不进仓库。
3. 下载记日志（username/时间/file sha256）备追溯。

## 步 3：lvguo-sync stable 登记刷新到现行 stable

三端登记改为（version/build/file/size/sha256/url 的 ?v= 取 sha 前 12 位）：
- ios: 2.7.0 / 242 / lvguo-2.7.0-ios-unsigned-noext.ipa / 16508351 /
  9121212bf1601a57cdf96672b9ca071a5e775acf32d3234b433e1b7d1d69ed13 /
  https://frosty-canyon-node.enzonic.dev/files/lvguo-ios-latest.ipa?v=9121212bf160
- android: 2.9.77 / 474 / lvguo-2.9.77-android-phone.apk / 40685767 /
  37d6d415e7618c59868a95aa85d7bee50f9c0f787c85f2af92764f5c7b19a533 /
  https://frosty-canyon-node.enzonic.dev/files/lvguo-android-latest.apk?v=37d6d415e761
- tv: 1.0.93 / 10094 / lvguo-tv-1.0.93.apk / 63432897 /
  ef708fb7208952e7f817d45e66d7813da367fbb9fa85fe1b2e3cf50fd74f02f5 /
  https://frosty-canyon-node.enzonic.dev/files/lvguo-tv-latest.apk?v=ef708fb72089

## 验收命令（部署后逐项读回）

A. 镜像摘 beta、stable 不变：
  curl -s https://frosty-canyon-node.enzonic.dev/manifest
  期望：无 "beta" 键；packages 三包 version/size/sha256 与上表一致。
  for f in lvguo-android-beta.apk lvguo-ios-beta.ipa lvguo-tv-beta.apk; do
    curl -sI https://frosty-canyon-node.enzonic.dev/files/$f | head -1; done
  期望：三行均 404/403。
  for f in lvguo-android-latest.apk lvguo-ios-latest.ipa lvguo-tv-latest.apk; do
    curl -sI https://frosty-canyon-node.enzonic.dev/files/$f | grep -iE "^HTTP|content-length"; done
  期望：200，长度 40685767 / 16508351 / 63432897。
B. sync 隔离与 stable 刷新：
  for p in ios android tv; do
    curl -s "https://lvguo-sync.go.altare.global/update/manifest?platform=$p"; echo; done
  期望：channel:"stable"、betaEntitled:false、无 beta 键；
  stable build 分别 242 / 474 / 10094，size/sha256 与步 3 一致。
  假 token 同上加 -H "Authorization: Bearer fake" 期望不变。
C. 验签拒绝路径（现即可验）：
  curl -s -o /dev/null -w "%{http_code}\n" \
   "https://lvguo-sync.go.altare.global/update/download?platform=ios&file=lvguo-ios-beta.ipa&exp=1&sig=deadbeef"
  期望：403（未登录/过期/假签名任一即拒）。
D. 正向签名下载：当前 beta 已被 stable 反超，老板账号应回 stable，
  无正向 beta 下载可验；待下一 beta build > stable 登记后，
  老板账号 manifest 应 channel:"beta" 带 10 分钟签名 downloadUrl，
  本人 token 可下、转发他人账号/过期后 403，届时补验，不冒充已验。
