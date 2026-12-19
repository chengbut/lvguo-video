# 绿果视频站源模块（lvguo）

红果短剧源，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo-latest.json

当前版本 4.0.23，sha256 `71d32b10059e19b2a3278f1a40cb663f1b0a6c14c8323822e3fdb48bc5648f79`，size 298084。

4.0.23 账号登录保障/防风控：业务拒绝持久化冷却（冷却内零请求）、429硬停不换身份、设备身份落盘不重复注册、登录同步防并发去重、写回撞风控整轮停；回推不设上限口径不动。device-unverified，待真机验证。

更新方式：替换本目录下 `lvguo.zip`（同时保留 `lvguo-<版本>.zip`）并更新 `lvguo-latest.json`，app 内置链接不用改。
