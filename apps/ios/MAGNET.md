# 磁力引擎（iOS 宿主 BT 边下边播）

磁力聚合源（magnetagg）`resolveMedia` 回 `type:"magnet"`、
`url` 即 `magnet:` 链接。宿主侧链路：

```
PlaybackEngine.load 认 url scheme == magnet
  → MagnetPlaybackCoordinator.prepare（单会话串行）
    → LibTorrent Session 加 magnet（顺序+头尾优先）
    → 等元数据，只选最大视频文件，其余 dontDownload
    → MagnetStreamServer 回环 HTTP（Range，piece 到齐才放行）
    → 等片头（max(8MB, 4 piece)）+ 尾部索引 piece
  → 以 isMagnetStream 回环流请求重走 load
  → 强制软件内核（KSPlayer/FFmpeg 认 MKV 等容器）
退出播放页 / 切非磁力内容 / 装载释放 → stop（删已下文件）
```

## 文件

- `LvguoNative/Player/MagnetEngine.swift`：协调器 + 字节源。
  `#if canImport(LibTorrent)` 包住真实现；无框架时点播明确报
  「引擎未编入本包」，不假装连接。
- `LvguoNative/Player/MagnetStreamServer.swift`：回环 Range
  服务器，请求区段 piece 未到齐就挂起连接等，不喂零字节。
- `PlaybackEngine.swift`：load 拦截、路由、退出停任务、
  审计/探针/媒体代理对磁力流的排除。
- `scripts/build-libtorrent.sh`：CI 现编 xcframework。
- `ci-build.sh`：Vendor 有框架时注入链接 + 编入核验
  （fail-closed）；无框架照常编无磁力包（本地开发）。

## 依赖选型与构建

XITRIX/LibTorrent-Swift（iTorrent 同作者，ObjC++ 桥
libtorrent，子模块钉 libtorrent 本体）。仓库无
Package.swift，只有 Xcode 工程，故不用 SPM：
CI 克隆钉版 commit → cmake 生成 libtorrent 工程 →
xcodebuild 编静态 LibTorrent.framework →
`-create-xcframework` → `apps/ios/Vendor/`（gitignore，
actions/cache 缓存）。工程文件不引用框架，靠
ci-build 命令行 build settings 注入，避免本地无框架
时工程打不开。

CI 补丁（只打克隆副本，锚点断言防上游变更静默失效）：

1. `TorrentHandle` 补 `setPieceDeadline/clearPieceDeadlines`
   薄封装（上游公开层无 piece 级优先接口，当前窗口
   优先靠它；Swift 侧 `MAGNET_PIECE_DEADLINES` 开关认）。
2. 加密口径对齐：libtorrent `encryption=OFF` 构建
   （不交叉编译 OpenSSL），桥工程定义同步改
   `TORRENT_DISABLE_ENCRYPTION`。代价：无 MSE 混淆
   加密、无 HTTPS tracker；magnetagg tracker 全 UDP，
   DHT 照常。升级路径：交叉编译 OpenSSL 静态库 +
   `encryption=ON` + 还原桥定义，三处同改。

许可证：LibTorrent-Swift / iTorrent 为 MIT，libtorrent
为 BSD，Boost 为 BSL-1.0（仅头文件）。分发包内应保留
相应版权声明（待发版时并入关于页/声明文件）。

## 已知限制

- 单会话串行：同时只跑一条磁力，新磁力停旧任务；
  同磁力重复 prepare 复用已下 piece。
- Session 全 App 只建一份不销毁（上游告警线程与
  dealloc 竞态，iTorrent 同口径）；换磁力只移除 torrent。
- 下载目录 `Caches/lvguo-magnet`，退出删文件，
  启动清扫残留；不跨启动续传。
- piece 长度由总长/piece 数推导（上游快照不暴露），
  字节→piece 映射 ±1 piece 安全边距，宁等不喂零字节。
- seek 到未下区段：窗口 deadline 拽下载，服务器挂起
  该 Range 直到 piece 到齐；无 deadline 补丁时退化为
  等顺序下载到达。
- 后台：靠现有音频后台模式续播；纯下载无播放时
  系统挂起即停（不做后台下载保活）。

<!-- build272 retrigger: previous run cancelled in queue -->
<!-- build272 retrigger2 -->

<!-- build272 retrigger3 -->
