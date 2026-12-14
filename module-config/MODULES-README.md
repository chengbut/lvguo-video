# 模块仓库（module-config）

绿果 app「添加站源模块 → 模块仓库」从这里拉取：app 每次打开面板都动态拉
`modules.json` 清单（直连 + 国内镜像竞速），按清单下载 zip 安装，下载后用
清单里的 `sha256` 校验。**模块更新/新增只动这个目录，不用发 app 新版，
面板里自动出现。**

清单地址（固定）：
`https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/modules.json`

## 清单格式

`modules.json` 的 `modules` 数组，每条字段顺序固定：

```json
{
  "id": "lvguo",
  "name": "红果短剧",
  "version": "4.0.1",
  "description": "一句话说明，面板里显示",
  "adult": false,
  "url": "https://raw.githubusercontent.com/chengbut/lvguo-video/native-rewrite/module-config/lvguo.zip",
  "sha256": "<zip 本体 sha256 小写 hex>",
  "size": 276130
}
```

`id`/`version` 必须与 zip 内 `manifest.json` 一致；`sha256`/`size` 是 zip
本体的实算值，填错 app 会校验失败装不上。zip 包根目录或唯一一层文件夹里
要有 `manifest.json` 和 `main.js`。

## 后续模块更新流程（定规）

每次模块出新版，同步更新到本仓库，app 里自动显示「更新」：

1. 新版 zip **覆盖固定名文件**（如 `lvguo.zip`、`hgai.zip`），同时保留一份
   带版本号的存档（如 `lvguo-4.0.2.zip`）；该模块若有 `<id>-latest.json` /
   `<id>-README.md` 一并更新。
2. 改 `modules.json` 里该条的 `version`、`sha256`、`size`、`description`
   （算 sha256：`sha256sum <id>.zip`；size 为字节数）。
3. 提交推送到 `native-rewrite` 分支。用户下次打开「添加站源模块」面板，
   该模块自动显示新版本号和「更新」按钮，点按即下载覆盖安装。

## 新增模块

1. 把 `<id>.zip`（固定名）放进本目录。
2. 在 `modules.json` 的 `modules` 数组里加一条（字段同上，`url` 指向本
   目录的固定名 zip，`adult` 按内容如实填）。
3. 提交推送，面板里自动多出一行可安装。

## 下架模块

从 `modules.json` 删掉该条即可（面板自动不再显示）；zip 文件可一并删除。
已安装用户不受影响。
