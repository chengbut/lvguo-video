# 绿果视频站源模块（lvguo）

红果短剧源，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo-latest.json

当前版本 4.0.25，sha256 `c038dcdcc3aaae1b5e8c0ccdd9995d4b1c8043e3d11e1326f0b1891074ac511e`，size 300477。

4.0.25 画质补全(2026-12-23游客态实测真人/漫剧/AI剧):官方档名优先于短边,横屏1080档(实际1280x720高码率)不再被压成720与真720档合并,菜单五档齐全默认1080;fallback原样请求不改签名参数(改参数恒回code=1),档位齐全零补打;App tab明文JSON直解修复App路,App路统一归一档位清单。登录/冷却/single-flight未动。仿真新版16项过+旧版对照复现,活体复验漫剧出1080档零补打,device-unverified待真机验证。

更新方式：替换本目录下 `lvguo.zip`（同时保留 `lvguo-<版本>.zip`）并更新 `lvguo-latest.json`，app 内置链接不用改。
