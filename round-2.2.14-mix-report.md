# 2.2.14 首页推荐流多分类混排 — 改动报告

只改一个文件：`ios-native/LvguoNative/Views/HomeView.swift`（711 行 → 1033 行）。未动版本号、未推送、未动其他文件（含 StationFeed）。

## 改了哪些位置（行号为改后文件）

| 位置 | 内容 |
|---|---|
| 3–8 | 新增文件级 `private enum MixedPageResult { success(DramaPage) / failure(Error) }`，混排并发取页的单成分结果 |
| 42–48 | 新增 @State `mixedNextPages: [String:Int]`、`mixedHasMore: [String:Bool]`（各成分独立页码/hasMore） |
| 66–70 | 新增常量 `mixedCategoryId = "__mixed_recommend__"` |
| 493 + 494–507 | 缓存恢复后调 `applyMixedCategoryIfNeeded()` + 选中迁移（见「缓存兼容」） |
| 531 | 无缓存路径：`categories = try await provider.categories(...)` 后调 helper，随后 `selectedCategory = categories.first` 自动落合成项 |
| 567 | `refreshCategories()` 成功替换分类表后调 helper（fresh 表不含合成项，靠 helper 补回） |
| 612–640 | `mixedComponents()`：按 name 含「漫剧」/「真人」/「AI」（大小写不敏感，`range(of:options:.caseInsensitive)`）识别成分，同种只取分类表先出现的一个，顺序 = 分类表顺序；合成项本身排除 |
| 642–663 | `applyMixedCategoryIfNeeded()`：成分 ≥2 才在 categories[0] 插合成项 `CatalogCategory(id: "__mixed_recommend__", name: "推荐")`；已在表里不重插；成分 <2 时摘掉残留合成项且选中回落第一个真实分类（兜底） |
| 666–686 | `interleaved(_:)`：多页 1:1:1 轮流取条交错合并，某页取空跳过 |
| 691–733 | `fetchMixedPages(provider:requests:timeout:)`：withTaskGroup 并发拉各 (成分,页码)，成败按成分顺序返回；任一成分抛取消错误且 `Task.isCancelled` 时整体抛 `CancellationError`，不记成分失败 |
| 741–747 | `loadFirstPage` 分流：`selectedCategory == mixedCategoryId` 时转 `loadFirstMixedPage` 后 return，原单分类主体一字未动 |
| 797–871 | `loadFirstMixedPage(provider:keepItemsOnFailure:)`：入口重置混排状态（nextPages 全 1、hasMore 全 true）→ 并发拉各成分第 1 页（timeout = homeCallTimeout）→ 成功页交错合并 + deduped；成分失败记日记「混排：分类 X 第一页失败，本轮跳过：…」且其页码停 1、hasMore 保持 true（下轮重试）；全部失败抛第一个错误，走与单分类第一页完全相同的 catch（取消行/keepItems 保留缓存/errorText+清空）；成功后照常 prefetchCovers + HomeCatalogCache.save（categories = 含合成项的当前数组、selectedCategory = 合成 id、items = 合并结果、hasMore = 任一成分仍 hasMore）；首个非空 warning 照单分类口径写 errorText |
| 879–883 | `loadNextPage` 分流：合成 id 时转 `loadNextMixedPage` 后 return，原主体一字未动 |
| 903–960 | `loadNextMixedPage(provider:)`：只对 `mixedHasMore == true` 的成分各拉其下一页（无 timeout，与单分类一致）→ 交错合并后 `deduped(items + new)` 追加；成分成功才推进其页码/hasMore，失败记日记「混排：分类 X 第 N 页失败，本轮跳过：…」；视图级 `page` 取本轮最高已拉页码，`hasMore` = 任一成分仍 hasMore；全部失败 → catch 写 errorText（与单分类一致），取消只记一行日记不记失败 |

## 混排状态如何重置

- `loadFirstMixedPage` 入口无条件重置：`mixedNextPages = [:]`、`mixedHasMore = [:]`，再按当前成分逐个置 页码 1 / hasMore true。切分类胶囊、切源重载都经 loadFirstPage，第一页永远从干净状态起。
- 成分失败不推进：页码与 hasMore 保持原值，下一轮 loadNextPage 会以同页重试该成分；成功成分各自推进，互不拖累。

## 缓存兼容怎么处理

- 新版缓存（已含合成项）：`applyMixedCategoryIfNeeded` 见合成项已在表里不重插；缓存 selectedCategory == 合成 id 时迁移判断第一条即不成立，尊重原选中。
- 老版缓存（无合成项）：恢复后 helper 按当前成分补插合成项到最前；若缓存 selectedCategory 恰等于第一个真实分类 id（老默认），改选合成项；选的是别的分类则不动。
- 存缓存口径不变：仍只在第一页成功时 save，入参 categories 为含合成项的当前数组，冷启动恢复即带合成项与混排第一页。

## 胶囊栏 / StationFeed 核对

- 胶囊栏就是 `ForEach(categories)` + 点按设 `selectedCategory` 并调 `loadFirstPage()`，无「真实分类」假设，合成项自然显示为第一颗「推荐」胶囊，渲染代码未改。
- StationFeed 未动：`categoryId: selectedCategory` 照传，合成 id 是稳定常量字符串，作池键没问题。

## 自查结果

- 引用核对（规则 6）：`CatalogCategory(id:name:)`、`DramaPage{items,hasMore,warning}`、`ModuleProvider.catalogPage(page:category:timeout:)`、`HomeCatalogCache.Payload(categories:selectedCategory:items:hasMore:)` / `save(moduleId:payload:)`、`DiaryStore.shared.add`、`Self.deduped`、`Self.isCancellation` 均已 grep 到定义逐个核对签名。
- 损坏扫描：`guard!`、`)??`、`[a-z0-9]!`、`,!` 无命中；括号计数 { 202/202、( 322/322 平衡。
- swift_pre_push_check 六类：
  1. 类型检查超时复杂表达式：新增表达式均为浅层；withTaskGroup 写法与 PlayerView 既有先例同形；缓存迁移的复合 if 为 4 个简单条件。通过。
  2. get-only 属性原地赋值：所有赋值/变异只落在 @State var（categories/selectedCategory/items/page/hasMore/混排两字典/errorText/loading/loadingMore），计算属性未动。通过。
  3. MainActor 隔离：两个混排分页函数均标 @MainActor（与原函数同口径）；`fetchMixedPages` 不碰 @State，只调 provider 与静态 `isCancellation`；TaskGroup 子任务只捕获 provider 与请求元组。通过。
  4. ViewBuilder 裸赋值：未改任何视图渲染代码。通过。
  5. struct 内闭包 [weak self]：全文无 weak/unowned 捕获。通过。
  6. 枚举关联值 ==：`MixedPageResult` 只用 switch 与 `if case .failure(let:)` 模式匹配，全文无 `== .success/.failure`。通过。
  7. 首次使用系统 API：无新系统/C API；`String.range(of:options:)` 在 PlaybackEngine/Downloads 已有先例，签名（label `of`/`options`、返回 Optional Range）核对无误。

## 已知口径说明

- 后续页成分失败的日记行用「第 N 页」表述（设计只给了第一页的原文格式，按同格式类推）。
- 单分类 `loadNextPage` 原 catch 不分取消；混排分支按 2.2.13 取消口径单独处理（只记日记），未改原路径。

## 主会话两遍复查补修（2026-12-05 23:52）

逐行过新代码时抓到一处迁移误伤：新版本缓存（分类表已含合成项）里用户亲手选了第一个真实分类（如真人剧）时，原迁移条件同样成立，下次冷启动会被改回「推荐」。已修：迁移前先记 cachePredatesMixed（缓存分类表不含合成项才算老缓存），迁移条件加上这一条；新缓存的选中一律尊重。损坏扫描干净，括号 203/203。其余交叉项（StationFeed 池键、refreshCategories 并发、切分类/切源经 loadFirstPage 重置混排状态、取消口径）核对无问题。
