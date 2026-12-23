# 三站合一源 adult3 1.0.13

Pornhub + XVideos + MissAV 合并为一个 18+ 源（adult:true，只与限制级源同组）。

- 首页推荐/最新/热门/高清三站合并交错；单站分类 Pornhub/XVideos/MissAV；题材日本/JAV/中文字幕/无码/素人/亚洲三站合并
- 1.0.13 画质补全：三站逐站实测官方档位后修齐——XV MP4 按官方文件名真档标注（实测 UrlHigh 实际 video_360p、UrlLow video_240p，旧版猜 720/360 虚标）；PH 用 mediaDefinitions 真实宽高并展开最高档 master 补真码率/分辨率、捡 master 里 defs 没列的档；master 无 RESOLUTION 的变体（纯音频轨）不冒充 720 档、文件名自带档位可认；同档去重只留最优一条进切换列表，被去重的同档备线进 backupUrls；竖屏按短边标档（720x1280 是 720 档）；猜档自适应 master 只在无已知高档时留作默认并标降级短缓存
- 默认最高档、低档兜底齐全、每档独立 URL 真能切；能力集双端交集（无 officialQuality），18+ 隔离不变
- 1.0.12：三站预算均分滚动，429 停扇出长冷却，验证页换镜像，空结果与拦截页分开，诊断条目不缓存
- 源保护不变：限速、身份固定、不探活不预取、不部署中转；签名播放地址 10 分钟短缓存

未真机验证：MissAV 本机被验证页挡未测到官方档位（按 surrit master 形状仿真），国内直连镜像与三站切换手感待真机。

sha256 e5ebd1b2869f6b1c0c1cfd61f5405330f6f725a5f433d5efd22a194527061e6a，size 21131。
