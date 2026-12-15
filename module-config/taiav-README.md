# Taiav 站源模块（taiav）

绿果视频站源模块，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/taiav.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/taiav.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/taiav-latest.json

当前版本 1.1.9，sha256 `efb5062a7e6a6b8835999708e83ac8a24e1b401636da362051ddc8532e79984d`。

1.1.9：搜索 stale 直返、perBase 3s+失败线冷却、本地标题索引联想、不触发逐条补抓详情。

1.1.8：搜索提速（缓存新鲜期 30 分钟、空结果缓存、快线优先、解析去双份、无结果页识别）。

1.1.7：搜索跳过 fetchText、每线 4s/总 8s、响应上限 2MB。

1.1.6：播放列表文本下发到主 variant + 密钥相对地址补绝对，修复宿主选流丢列表、播放器重拉走代理卡片头广告。

更新方式：替换本目录下 `taiav.zip`（同时保留 `taiav-<版本>.zip`）并更新 `taiav-latest.json` 与 `modules.json` 中 taiav 条目，app 内置链接不用改。
