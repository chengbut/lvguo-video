# MaMa短剧源 mama 1.0.0

成人短剧独立源（18+隔离，adult=true），站点 mamaduanju.com 官方公开 JSON 接口：
分类/列表/搜索/建议/详情/多线路 HLS 取流，免登录。

付费口径（2027-01-02 实测）：全站约 35798 部，绝大多数仅第1集免费，
后续集 48 金币/集或 VIP（playInfo 对锁定集返回 errorCode=3002 coin required）。
本源只播官方免费集，锁定集在选集与报错中如实标注金币/VIP，不绕付费墙。
SEO 站 mamaduanjubv.cn / mamaduanju365.com / mamaduanju88.com 从 VM 与 Mac 均连接超时，
无法验流，未采用。

联网仿真：分类/列表/搜索/建议/详情/第1集取流（3线路 m3u8）通，第2集锁定报错符合预期。真机未验。
