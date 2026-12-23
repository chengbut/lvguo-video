# Taiav 站源模块（taiav）

绿果视频站源模块，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/taiav.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/taiav.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/taiav-latest.json

当前版本 1.1.11，sha256 `84b168c66697f3e3de87bba1e09be443201c895999e9108b042b9e1bc15d8423`。

1.1.11：画质封顶解除。2026-12-23 实测 6 样本：官方详情页画质下拉框只有一个选项 1280=720P，取流只回单档 media playlist（中段分片约 0.79-1.27 Mbps），官方现行仍只下发 720P，本版不假装把现行画质变高。解除源侧三处封顶：详情页官方渲染更高档选项时自动用最高档（只用页面渲染值、不猜档，被拒/失败回退 720P 并短记），API 多候选按真实高度选（旧版含 1280 的地址加分会压过 1080 候选），master 多档不再截断 ≤720 且同档高码率优先、quality 如实声明。本地 28+13 项 mock 全过，实测取流 2 样本正常，device-unverified（真机未验）。

1.1.10：请求预算按剩余线路动态分（三线都试到）、后续页真 404 首线认定到底并短缓存、取流 API 未知字段捞 m3u8 且页面地址不再当播放地址、链接锚点兜底解析不串卡、hots/分类/详情去重复回源、播放列表保留 data:/skd: 并归一相对地址。本地 28 项 mock 全过，device-unverified（真机未验）。

1.1.9：搜索 stale 直返、perBase 3s+失败线冷却、本地标题索引联想、不触发逐条补抓详情。

1.1.8：搜索提速（缓存新鲜期 30 分钟、空结果缓存、快线优先、解析去双份、无结果页识别）。

1.1.7：搜索跳过 fetchText、每线 4s/总 8s、响应上限 2MB。

1.1.6：播放列表文本下发到主 variant + 密钥相对地址补绝对，修复宿主选流丢列表、播放器重拉走代理卡片头广告。

更新方式：替换本目录下 `taiav.zip`（同时保留 `taiav-<版本>.zip`）并更新 `taiav-latest.json` 与 `modules.json` 中 taiav 条目，app 内置链接不用改。
