# 黄果短剧站源模块（hgai）

绿果视频站源模块，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/hgai.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/hgai.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/hgai-latest.json

当前版本 2.1.11，sha256 `4355827e839dd8bf050bcc4cf8de60c2a6e410a24dda2218ef3444d562a16dd2`。封面走 WebP+coverCrypto，需宿主 216+；device-unverified。

更新方式：替换本目录下 `hgai.zip`（同时保留 `hgai-<版本>.zip`）并更新 `hgai-latest.json`，app 内置链接不用改。
