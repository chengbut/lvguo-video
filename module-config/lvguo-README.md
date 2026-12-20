# 绿果视频站源模块（lvguo）

红果短剧源，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo-latest.json

当前版本 4.0.24，sha256 `d106557eb8e86b4be77e5f24416e8b4beb0620ec7be31ac3c6506687deee8b45`，size 298932。

4.0.24 历史回推防超时（日记571/572）：写回18秒时间盒超时即停下次续推、本批优先、分集ID缓存+指纹前置、deleted墓碑防复活、reason区分timebox/risk/round_cap。仿真14项过，device-unverified待真机验证。

更新方式：替换本目录下 `lvguo.zip`（同时保留 `lvguo-<版本>.zip`）并更新 `lvguo-latest.json`，app 内置链接不用改。
