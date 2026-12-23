# 绿果视频站源模块（lvguo）

红果短剧源，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo-latest.json

当前版本 4.0.27，sha256 `88c1b45ccf7a737a63d54fd2db3469bc221cd8acb59fb42760f0db73395cb376`，size 301993。

4.0.27 下架误判修复(日记640《一昭成名》第49集):空响应/限流不再误判官方下架,明确下架才负缓存60秒(旧10分钟),重试真重试;取流预算重分配给换身份/分集id重映射留恢复时间,第6集起跳过无权益网页路,重映射按集号标题匹配。含4.0.26全部。仿真分类/搜索/详情/取流通,真机未验。

更新方式：替换本目录下 `lvguo.zip`（同时保留 `lvguo-<版本>.zip`）并更新 `lvguo-latest.json`，app 内置链接不用改。
