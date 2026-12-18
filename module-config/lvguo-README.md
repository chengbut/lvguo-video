# 绿果视频站源模块（lvguo）

红果短剧源，固定拉取地址（永远指向最新版，app 内置这个即可）：

- 直连：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 国内镜像：https://gh-proxy.com/https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip
- 版本信息：https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo-latest.json

当前版本 4.0.22，sha256 `7ece0049bd4c204522f9a411a12ac2519975ad0862617581457df9822d90de78`，size 293049。

4.0.22：红果更新立马跟上——无精确命中补名称联想（走风控熔断），搜索/分类缓存 90 秒、详情/联想 60 秒，刚更新的新剧搜得到且排第一；安全与速度质量并重，防封限速退避、已登录不轮换身份、完整画质阶梯（1080/720/540/480/360）不动。

更新方式：替换本目录下 `lvguo.zip`（同时保留 `lvguo-<版本>.zip`）并更新 `lvguo-latest.json`，app 内置链接不用改。
