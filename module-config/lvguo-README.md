# 绿果视频站源模块（lvguo）

红果短剧源，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo-latest.json

当前版本 4.0.26，sha256 `4bfdd7c4f0d203f5cfc690be0de2414aae4a1b26274c43a8b78ade3effb62355`，size 301297。

4.0.26 新剧档位不全不冻缓存(主人验收重点):新剧/新集刚发布官方档位未全量时,不全清单只短缓存30秒(媒体+引擎模型双层),下次播放自动复查补齐高档;五档齐全才长缓存零补打。含4.0.25画质补全(档名优先/fallback原样/App路修复)。登录/冷却/single-flight未动。仿真21项过+旧版对照复现冻结,今日新剧活体五档齐,device-unverified待真机验证。

更新方式：替换本目录下 `lvguo.zip`（同时保留 `lvguo-<版本>.zip`）并更新 `lvguo-latest.json`，app 内置链接不用改。
