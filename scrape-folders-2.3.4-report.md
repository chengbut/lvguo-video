# 2.3.4：片库设置加「可刮削的文件夹」

用户原话：齿轮里加一个选项就是可刮削的文件夹选项。

## 做法

片库设置（齿轮 → `LibrarySettingsView`）新增「可刮削的文件夹」一节，
插在 TMDB Key 节与 Bangumi 节之间：

- 列表读 `LibraryStore.watchedFolders`（持续刮削名单，
  `scrape-watched.json` 落盘），按当前文件源 `sourceId` 过滤，
  只显示当前源的；每行文件夹名 + 垃圾桶按钮，点即移除。
- 底部一行「添加文件夹」→ `NavigationLink` 进现有
  `FileSourceOpenView(source:)`（文件浏览），在文件夹里长按
  选「刮削此文件夹」即可加入；没有另造选夹器。
- 移除后该文件夹不再参与持续刮削回查；已入库的剧目不动，
  不删任何已有数据。移除记一行日记（`刮削名单移除：…不再自动回查`）。

## 改动

- `Files/ScrapeLibrary.swift`：
  - `watchedFolders` 由 `private var` 改为 `@Published private(set) var`，
    设置页随名单变化自动刷新（刮完新文件夹回来列表即更新）。
  - 新增 `watchedFolders(forSource:)`（按源过滤）、
    `removeWatched(sourceId:folderRef:)`（删条目 + 落盘 + 记日记）。
- `Views/LibraryViews.swift`：
  - `LibrarySettingsView` 加 `let source: FileSource` 与
    `@EnvironmentObject library: LibraryStore`，新增文件夹一节；
    唯一调用点（齿轮 sheet）改为 `LibrarySettingsView(source: source)`。
- 版本 2.3.3/build 61 → 2.3.4/build 62（四处全改）。

## 核对

- 引用逐个 grep 到定义：`watchedFolders(forSource:)`、
  `removeWatched`、`FileSourceOpenView`、`libraryStore` 环境注入、
  `DiaryStore.shared.add`、`AppData.writeJSON` 均有定义；
  `LibrarySettingsView` 仅一处调用，已改。
- 五类静态检查：无复杂表达式、无 get-only 原地赋值（类内改动合法）、
  MainActor 一致（LibraryStore 为 @MainActor，按钮动作在主线程）、
  ViewBuilder 内无裸赋值、无新增系统/C API。
- 损坏签名扫描（`guard!`、`)??`、`[a-z0-9]!`、`,!`）：干净。
- 自查：单源只显示本源文件夹；站源无此入口不受影响；长文件夹名
  `lineLimit(1)`；空名单显示“还没加文件夹。”。
- 一处复查发现并已修：`removeWatched` 里字典下标可选链会产生
  双重 Optional，日记行会印出 `Optional(...)`，已改用 `flatMap` 展平。

## CI 失败与修复（第一推 ac71c562 失败）

- run 47831159291 失败，报错原文：
  `ScrapeLibrary.swift:261:13: error: value of type 'LibraryStore' has no member 'scrapeQueue'`
  及 230/247/252 行 `cannot find 'scrapeQueue' in scope`。
- 原因：我改 `watchedFolders` 那行时替换块多含了上一行，
  把 `private var scrapeQueue: [ScrapeJob] = []` 一并删掉了。
- 修复：补回该行，并用 2.3.3 原文全量 diff 核对：本轮改动
  只剩上述三处（@Published、两个新方法、设置页一节 + 调用点），
  其余零差异。重新推送。
