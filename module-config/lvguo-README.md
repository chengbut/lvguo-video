# 绿果视频站源模块（lvguo）

红果短剧源，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo-latest.json

当前版本 4.0.18，sha256 `e5ce8ffe61d62bd3f40e19b1653b896edda3d02fafea574866ff36e5851770ec`，size 288849。

4.0.18：解除同步写回每日 60 次上限，手动同步可继续写回红果收藏/进度；源保护保留（写间隔 1.5~3.5 秒随机限速、撞风控冷却 30 分钟、单轮封顶 200 次，剩余下次同步继续）。

更新方式：替换本目录下 `lvguo.zip`（同时保留 `lvguo-<版本>.zip`）并更新 `lvguo-latest.json`，app 内置链接不用改。
