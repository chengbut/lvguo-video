# 绿果视频站源模块（lvguo）

红果短剧源，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo-latest.json

当前版本 4.0.32，sha256 `cb955fc219ed34c2eb1e018cb8a76b85dd8b2673c74fc1c27786a71d768707cd`，size 305239。

4.0.28 空响应退避熔断(日记658《一昭成名》78集):官方间歇空正文时签名+App双路都空即全局冷却45秒,不再扇出官网/换身份/重映射,冷却期直接报暂时失败不发取流请求,同集并发单飞合并,成功清冷却。真下架判定不变。含4.0.27全部。离线单测+审计过,真机未验。

4.0.27 下架误判修复(日记640《一昭成名》第49集):空响应/限流不再误判官方下架,明确下架才负缓存60秒(旧10分钟),重试真重试;取流预算重分配给换身份/分集id重映射留恢复时间,第6集起跳过无权益网页路,重映射按集号标题匹配。含4.0.26全部。仿真分类/搜索/详情/取流通,真机未验。

更新方式：替换本目录下 `lvguo.zip`（同时保留 `lvguo-<版本>.zip`）并更新 `lvguo-latest.json`，app 内置链接不用改。

4.0.29 日记640-662:空返回/下架只报一句真实原因供失败页透传;同集锁等待2.5s、取流总预算11s压进宿主超时。含4.0.28空响应熔断+4.0.27下架误判修复。真机未验。

4.0.30学官方降密度:签名路成功即返回不补档多打一路;签名路空响应立即熔断冷却不打第二路。含4.0.29全部。真机未验。

4.0.31空返回全局冷却5分钟起指数退避至30分钟封顶,冷却期零官方请求;单次取流只走一路登录态优先,空返回不换身份不扇出。真机未验。

4.0.32匿名恢复原取流五档(device_level=1,签名fallback+App tab/player 1004/1001+前5集官网兜底);多设备多匿名身份整套指纹绑定持久化克制轮换,单身份空返回只冷却该身份换下一套,多身份都空才全局冷却;账号彻底隔离只保收藏/历史/记录,账号凭证与账号设备不进取流/目录/搜索/详情/推荐、不与身份池关联。真机未验。
