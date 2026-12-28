# 绿果视频站源模块（lvguo）

红果短剧源，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo-latest.json

当前版本 4.0.39，sha256 `07422c7cf37b16f1ae932e5928b491dd5295011eb0f8d66f1893b437edd04144`，size 305069。

4.0.39模块标准审计整改:缓存分级列表18min/详情15min(播放链标准30min与同集取流10min红线冲突保留10min);动态题材分类现抓;「全部」/all走默认分类真人剧;403立刻停+熔断不换设备/换路/换域连刷,多路遇403/429停扇出已有档照常播。官方App已至7.5.1(iOS 2026-12-25/26),整套画像/Medusa字段未知不盲升,保留7.4.7.32画像。账号隔离匿名/空包不扇出/五档默认最高不变。离线模拟测试过,真机未验。

更新方式：替换本目录下 `lvguo.zip`（同时保留 `lvguo-<版本>.zip`）并更新 `lvguo-latest.json`，app 内置链接不用改。
