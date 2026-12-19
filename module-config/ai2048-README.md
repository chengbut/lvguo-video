# 2048AI短剧站源模块（ai2048）

绿果视频站源模块，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/ai2048.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/ai2048.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/ai2048-latest.json

当前版本 1.0.17，sha256 `aef6d25ea69ad9a0ee4bbfeb222be908ecad84eaf2ed148587df9de400126280`。

更新方式：替换本目录下 `ai2048.zip`（同时保留 `ai2048-<版本>.zip`）并更新 `ai2048-latest.json` 与 `modules.json` 对应条目，app 内置链接不用改。modules.json 只能走 catalog_guard.py update --push，不许手改。
