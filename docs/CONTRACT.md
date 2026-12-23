# 三端共用契约（统一登记）

- 对外版本号：三端统一 `1.0.0.0` 为起点（2026-12-24 起）；之后各端独立计数、改谁谁递增（只改哪端哪端升，另两端不动，不锁步同号）；每端末位 +1：`1.0.0.1`、`1.0.0.2`……`1.0.0.9`，满 10 进位 `1.0.1.0`，每段 0-9 十进制进位。内部号只增不重置
  （iOS build 244 / 安卓 versionCode 479 / TV 10097），覆盖更新靠内部号。
- iOS 包内 `CFBundleShortVersionString` 按 Apple 三段规范写 `1.0.0`，
  AltStore 源 version 同三段、buildVersion 判新。
- 源模块契约：见 `docs/module-profile-spec.md`；模块清单
  `module-config/modules.json` 路径与直链不变，更新走 catalog_guard。
- 同步/日记/更新检查判新一律认内部构建号，不认对外版本号大小；
  安卓四段版为新纪元，恒高于旧三段版。
- Go 核心已归档 `archive/go-core/`，其模块 manifest/更新协议与
  Swift/Kotlin 两端实现同构，改协议先改本文与 module-profile-spec。
