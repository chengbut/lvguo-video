# 2.2.20 宿主侧准备工作报告：模块账号资料显示 + 模块收藏同步

日期：2026-12-07。只改代码，不推送、不打包、不改版本号、不做静态检查（总理大主管做两遍检查）。

约定前提（模块侧按此提供）：`accountEntry("status")` 返回 `{ok, data:{loggedIn, name, avatar}}`（avatar 为 https 直链图片，见 `module-profile-spec.md`）；历史同步每条带 `favorite: true/false`（缺失 = 以本机为准），收藏条目带 title + 源内 id + cover，零进度也照常给。

## 改动 1——顶部头像 + 名字显示

### `ios-native/LvguoNative/Modules/ModuleProvider.swift`

- **:6–13 新增 `ModuleAccountProfile` 结构体**（文件级）：`loggedIn: Bool`、`name: String`、`avatarURL: URL?`；计算属性 `displayName`（名字为空时回落「模块登录」）。只进界面显示，不进日记、不落盘。
- **:334–356 新增 `accountProfile() async -> ModuleAccountProfile?`**：沿用 `accountStatusSummary()` 的解包方式（`{ok, data}` 信封或直接字典，`ok=false` 返回 nil）；只认 `avatar` 字段，`https`/`http`  scheme 才接受为 URL，其余（空串、相对地址、非法 scheme）置 nil。日记只记两个布尔：「账号资料读取：模块 X（已登录/未登录，有头像：是/否）」——名字和头像 URL 绝不进日记。

### `ios-native/LvguoNative/Views/MineView.swift`

- **:30 新增 `@State private var loggedInProfile: ModuleAccountProfile?`**：当前要在顶部显示的已登录模块资料；多个模块时取第一个已登录的，都没登录时为 nil。
- **:222–252 `moduleLoginSection` 顶部改写**：有头像 URL 时用 `AsyncImage` 圆形显示（24×24，`clipShape(Circle())`），`.success` 以外（空态/失败）回退现在的 `person.circle` 通用图标；无头像时沿用通用图标。标题位显示 `loggedInProfile?.displayName ?? "模块登录"`（即账号名；未登录保持「模块登录」）。副标题「登录模块账号、同步观看历史」不动；各模块行与「登录」按钮不动。
- **:378–391 新增 `refreshLoginProfile()`**：逐个读登录模块的 status，取第一个已登录的资料存入 `loggedInProfile`；都不登录或都查不到时清掉（顶部回落通用图标 +「模块登录」）。
- **:143–145 进「我的」页刷新**：`NavigationStack` 加 `.onAppear { Task { await refreshLoginProfile() } }`。
- **:406 登录页关闭后刷新**：`handleLoginSheetDismiss` 里 pullSession 之后、同步历史之前调 `await refreshLoginProfile()`，刚登上的账号头像 + 名字立即显示。

## 改动 2——收藏同步

### `ios-native/LvguoNative/Data/Stores.swift`

- **:382 `StationHistoryEntry` 新增瞬态标记 `favoriteFromModule: Bool = false`**：只表示“这条的收藏标记由模块明确给出”，不进 `toJSON`/`fromJSON`、不落盘。
- **:522–530 `ModuleHistorySync.entries` 解析收藏**：认 `favorite`，兼认 `isFavorite`，`favorite` 优先；字段缺失或为 null 都算“模块没给”（`favoriteFromModule` 保持 false）。给了则 `entry.favorite = JSON.dictBool(...)` 并置 `favoriteFromModule = true`。
- **:588–613 `HistoryStore.mergeSynced` 合并规则改写**：签名由 `-> Int` 改为 `-> (merged: Int, favorites: Int)`（唯一调用方见下）。同 dramaId 时：模块明确给了 favorite 才以模块为准（true 置收藏，false 取消，即便本机之前收藏过也以模块为准）；没给时保留本机旧条目的收藏标记（原有继承行为）。`favorites` 计数 = 并入后 `favorite == true` 的条数。零进度仍可建条、本地独有条目不动不删、300 条上限、一次落盘均不变。

### `ios-native/LvguoNative/Views/MineView.swift`

- **:427–430 `invokeSyncHistory`**：接元组 `let (merged, favorites) = historyStore.mergeSynced(parsed)`；日记行改为「历史同步：模块 X 返回 N 条、并入 M 条（其中收藏 K 条）」。界面提示文案不动。同步触发不动（手动「同步历史」+ 登录后自动同步）。

显示不用动：历史页默认只显示收藏、封面星标角标、详情页星标均已存在，同步进来的收藏直接出现在那里。

## 改动 3——约定文档

### `~/workspace/lvguo-native/module-profile-spec.md`

- 追加「收藏同步约定」一节：通道（现有历史同步，不新增命令）、每条形状（`favorite` / `isFavorite` 别名规则）、语义（true 置收藏 / false 取消 / 缺失保留本机；零进度建条需 title + 源内 id + cover）、宿主行为（合并规则、显示、日记行格式）。与头像约定在同一份文档。

## 完整文件清单

| 文件 | 改动 |
| --- | --- |
| `ios-native/LvguoNative/Modules/ModuleProvider.swift` | 新增 `ModuleAccountProfile`（:6–13）、`accountProfile()`（:334–356） |
| `ios-native/LvguoNative/Views/MineView.swift` | 新增 `loggedInProfile` state（:30）、顶部头像 + 名字显示（:222–252）、`refreshLoginProfile()`（:378–391）、进页刷新（:143–145）、关页后刷新（:406）、同步日记行（:427–430） |
| `ios-native/LvguoNative/Data/Stores.swift` | `favoriteFromModule` 瞬态标记（:382）、`entries` 解析 favorite（:522–530）、`mergeSynced` 新合并规则 + 元组返回（:588–613） |
| `~/workspace/lvguo-native/module-profile-spec.md` | 追加收藏同步约定 |

未动：`module-config/`、登录流程本身（唤起、WebView、pullSession）、`record()` 的进度回写收藏继承、`setFavorite`/`favoriteEntry`、历史页/详情页显示、版本号。

## 验收点

### 日记里应出现的行

1. 进「我的」页或登录页关闭后（模块已登录且给了头像）：`账号资料读取：模块 lvguo（已登录，有头像：是）`；未登录：`…（未登录，有头像：否）`。名字与头像 URL 不得出现在任何日记行。
2. 同步历史后：`历史同步：模块 lvguo 返回 N 条、并入 M 条（其中收藏 K 条）`——K 与模块给的 `favorite: true` 条数一致。

### 界面应有的变化

1. 未登录：顶部保持通用图标 +「模块登录」/「登录模块账号、同步观看历史」，与现在一致。
2. 模块登录成功后（status 已登录且给了 name/avatar）：顶部立即变为圆形头像 + 账号名；退出「我的」页再进仍显示（进页刷新）。
3. 模块给了 name 但没给 avatar：显示账号名 + 通用图标；avatar 地址非法/拉取失败：回退通用图标，不报错。
4. 同步后：模块 `favorite: true` 的剧出现在历史页（默认只显示收藏）且带封面星标角标；零进度收藏条目有封面、可点进详情；模块 `favorite: false` 的剧若本机曾收藏过，同步后取消收藏；模块没给 favorite 字段的条目，本机收藏标记保持不变。
5. 「登录」「同步历史」按钮行为不变；未登录模块的行不受影响。

### 需模块侧配合才能验收的前提

- status 须在登录刚完成时即反映登录态（否则关页后刷新仍取到未登录，头像出不来）；
- 收藏条目须带齐 title + 源内 id + cover，否则条目解析跳过。
