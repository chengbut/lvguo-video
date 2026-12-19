# Taiav 站源模块（taiav）

绿果视频站源模块，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/taiav.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/taiav.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/taiav-latest.json

当前版本 1.1.10，sha256 `bf9942426adf003305b3ba95dbc3248d47dc5e8c184c8654dd1ba423e27e387d`。

1.1.10：请求预算按剩余线路动态分（三线都试到）、后续页真 404 首线认定到底并短缓存、取流 API 未知字段捞 m3u8 且页面地址不再当播放地址、链接锚点兜底解析不串卡、hots/分类/详情去重复回源、播放列表保留 data:/skd: 并归一相对地址。本地 28 项 mock 全过，device-unverified（真机未验）。

1.1.9：搜索 stale 直返、perBase 3s+失败线冷却、本地标题索引联想、不触发逐条补抓详情。

1.1.8：搜索提速（缓存新鲜期 30 分钟、空结果缓存、快线优先、解析去双份、无结果页识别）。

1.1.7：搜索跳过 fetchText、每线 4s/总 8s、响应上限 2MB。

1.1.6：播放列表文本下发到主 variant + 密钥相对地址补绝对，修复宿主选流丢列表、播放器重拉走代理卡片头广告。

更新方式：替换本目录下 `taiav.zip`（同时保留 `taiav-<版本>.zip`）并更新 `taiav-latest.json` 与 `modules.json` 中 taiav 条目，app 内置链接不用改。
