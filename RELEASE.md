# 发布清单（iOS 更新检查 + SideStore 源）

绿果 iOS 版是未签名 IPA，靠 SideStore（或 AltStore，源格式兼容）侧载。
两条更新通道，互不依赖：

1. **应用内检查更新**：启动时（或「我的 → 检查更新」手动）直接查
   GitHub Releases 最新发布
   `https://api.github.com/repos/chengbut/lvguo-video/releases/latest`，
   发现新版弹窗，一键跳 SideStore 安装。**不读源 JSON**——源文件
   忘了更新也不会让应用内检查失效，它只认 GitHub 发布本身。
2. **SideStore 源**：仓库根目录 `altstore-source.json`，用户把源加进
   SideStore 后，在 SideStore 里看到新版并一键更新。这一条靠源文件
   及时更新，所以每次发布都要按下面清单改它。

## 源地址（给用户）

```
https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/altstore-source.json
```

用户添加步骤（SideStore）：打开 SideStore → Browse → Sources →
右上角 `+` → 粘贴上面的地址 → 添加。之后在 Browse 里找到「绿果」
即可安装/更新。应用内「我的 → 检查更新 → 添加到 SideStore」也能
一键添加（没装 SideStore 时会给出地址复制）。

## 每次发布要做的事

1. **版本号**：iOS 工程 `MARKETING_VERSION` 与
   `CURRENT_PROJECT_VERSION`（build 号）升到新版
   （`ios-native/LvguoNative.xcodeproj/project.pbxproj`，
   App 与 Widgets 两个 target 都要改，保持一致）。
2. **GitHub Release**：tag 用 `v<版本>`（如 `v2.4.6`；如需同版本
   重发只升 build，tag 可写 `v2.4.6+74`，应用内检查会用 `+` 后的
   build 号与本机 build 做 tie-break）。发布说明写清本版更新内容
   ——应用内弹窗直接展示它。
3. **IPA 资产命名（双包，2026-12-20 主人定）**：每次发布同时挂
   两个资产到该 Release 下：
   - 带扩展原版 `lvguo-<版本>-ios-unsigned.ipa`（含
     `Payload/*.app/PlugIns/LvguoWidgets.appex`，灵动岛
     Live Activity 可用）；
   - 去扩展版 `lvguo-<版本>-ios-unsigned-noext.ipa`（删
     `Payload/*.app/PlugIns/*.appex` 后重打包，只丢灵动岛，
     播放不受影响）。LiveContainer+SideStore 二合一安装时
     「应用包含扩展」弹窗可能出不来、签名卡死，去扩展版
     避开这个坑。
   CI（`build-ios.yml` Package 段）同产
   `lvguo-native-unsigned.ipa` 与
   `lvguo-native-unsigned-noext.ipa` 两个 artifact，发布时
   改名成上面两个资产名一起上传，缺一不可；上传后读回
   资产 size/digest 核对，并抽查去扩展版 zip 清单里没有
   `.appex`。
4. **更新 `altstore-source.json`**：在 `apps[0].versions` 数组**最前面**
   插入一条新版本（新版在前，旧条目保留，SideStore 按第一条判
   最新），逐项填：
   - `version`：版本号，不带 `v`（如 `"2.4.6"`），与
     `MARKETING_VERSION` 一致；
   - `buildVersion`：build 号字符串（如 `"74"`），与
     `CURRENT_PROJECT_VERSION` 一致；
   - `date`：发布日期，ISO 8601（如 `"2026-12-20T00:00:00+08:00"`）；
   - `downloadURL`：**优先指向去扩展版** Release 下载直链
     `https://github.com/chengbut/lvguo-video/releases/download/v<版本>/lvguo-<版本>-ios-unsigned-noext.ipa`
     （主人定：SideStore 源默认给去扩展版，带扩展原版留在
     Release 资产里给需要小组件/灵动岛的人手动下）；
   - `size`：**去扩展版** IPA 文件字节数（整数，发布后按
     资产实际大小填，SideStore 用它显示大小并校验下载；
     应用内更新也认源首条的 downloadURL/size）；
   - `altstore-source-cn.json` 同步改同一条：cn 的
     downloadURL 若走 Enzonic 镜像
     （`lvguo-ios-latest.ipa`），镜像同步的必须是去扩展版
     且 size 与源条目一致，否则 cn 改指 GitHub 去扩展版
     资产（可带 gh-proxy 前缀）——镜像还是带扩展全量包时
     size 对不上，SideStore 校验会失败、应用内镜像直链
     也不会挂（自动回落 downloadURL 备用线，不下错包）；
   - `localizedDescription`：本版更新说明摘要（可只写一句 +
     发布页链接，完整说明在 Release 页）。
   改完用 `python3 -m json.tool altstore-source.json` 验一遍 JSON
   合法，再随发布一起推到 `native-rewrite` 分支（源地址读的就是
   这个分支的文件，推上去即生效，无需另行部署）。
5. **自查**：旧版 App 启动应弹窗提示新版（自动检查开着时）；
   SideStore 刷新源后应显示新版本号，且源首条
   downloadURL/size 对应去扩展版资产；Release 下带扩展与
   去扩展两个资产都在。两边有一边没更新，先查 Release
   是否标为 Latest、源 JSON 是否已推送。CI 绿≠真机好，
   去扩展版等主人真机装验（LiveContainer+SideStore
   签名不再卡扩展弹窗）后才算闭环。

## 不用动的东西

- 源的 `identifier`（`com.lvguo.video.source`）、App 的
  `bundleIdentifier`（`com.lvguo.video`）、`iconURL`、`tintColor`
  发布时不用改；改了 identifier 用户那边会变成两个源。
- 应用内检查的接口地址、SideStore/AltStore 跳转 scheme 写在
  `ios-native/LvguoNative/Data/UpdateChecker.swift`，仓库改名或
  源文件挪位置时才需要同步改那里的 `sourceURLString` 等常量。
