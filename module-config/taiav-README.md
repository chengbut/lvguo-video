# Taiav 站源模块（taiav）

绿果视频站源模块，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/taiav.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/taiav.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/taiav-latest.json

当前版本 1.1.6，sha256 `65da36130f8752470c4422869c9e72bc679e1eedd7e35c69acac58d43eee2813`。

1.1.6：播放列表文本下发到主 variant + 密钥相对地址补绝对，修复宿主选流丢列表、播放器重拉走代理卡片头广告。

更新方式：替换本目录下 `taiav.zip`（同时保留 `taiav-<版本>.zip`）并更新 `taiav-latest.json` 与 `modules.json` 中 taiav 条目，app 内置链接不用改。
