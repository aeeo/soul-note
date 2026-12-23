# 灵魂便签 · soul-note

贴在桌面上的轻便备忘录：随手记，随时找。

这是一个**本地**文本便签应用。桌面便签可以直接写；管理器可以搜索、归档、恢复和永久删除多条便签。没有账号、云同步、网络请求或遥测。数据只保存在当前用户的 `notes.json` 里。

原型：[完整界面草稿 v1.html](完整界面草稿%20v1.html)

上面的链接是项目目录里的可点击 HTML 原型，用来固定信息架构与交互；真实运行的质感以平台原生窗口为准。截图不是验收依据。

## 功能

- **多条便签**：管理器侧栏按「全部便签 / 桌面上的 / 已归档 / 回收站」筛选，并显示各分类计数。
- **贴桌面**：每张便签可以放在 `desktop`（桌面层）、`float`（悬浮）或 `hidden`（只在管理器里）。桌面便签失焦后沉到桌面层，点击编辑时临时浮起；悬浮便签始终在其他应用上方。
- **自动保存**：正文和标题边写边保存；写之前不会弹保存按钮。
- **搜索**：按空格分词，标题和正文都要全部命中，大小写不敏感。
- **归档 / 回收站**：都保留内容，可恢复；永久删除需要在自定义确认框里再次确认，必须先移入回收站。
- **窗口恢复**：每张便签的位置和大小写回 `notes.json`；macOS 管理器记住自己的窗口位置，Windows 管理器每次启动居中。
- **本地优先**：不联网、不上传、不做遥测；服务/托盘不监听端口。
- **MCP**：应用自带原生 stdio MCP helper，和 GUI、CLI 共用同一份本地状态。

## 双栈

按 soul-space 的双栈约定，本应用两端各自实现、各自构建、各自出包：

| 平台 | 技术栈 | 入口与产物 |
| --- | --- | --- |
| macOS | Swift 6 + SwiftUI / AppKit，菜单栏 App（无 Dock 图标） | `Package.swift`；`build/SoulNote.app` |
| Windows | Tauri 2 + Rust；托盘、管理器、多窗口便签 | `windows/Cargo.toml`；`build/windows-x64` 与便携 zip |

两端**不共享业务源码**，但共享：

- `notes.json` 数据格式；
- CLI JSON 字段、退出码与动作语义；
- 10 个 MCP 工具名与参数；
- 验收约定与限制（标题 200 / 正文 100000 Unicode 标量、查询语义、归档/回收站规则等）。

Windows 的 Tauri 管理器和便签页面通过 Tauri invoke 调用同一 Rust 核心；原生 MCP helper 是可选的自动化入口，不参与 GUI 业务调用。

`project.json` 的 `runtimes.application.shape` 是单值，按双栈约定先写 `swift`；Windows 的 `tauri` 形态在 `language`、`commands` 和 `windows/` 中说明。

## 数据

默认数据路径：

- macOS：`~/Library/Application Support/SoulNote/notes.json`
- Windows：`%APPDATA%\SoulNote\notes.json`

设置环境变量 `SOUL_NOTE_DATA_DIR` 可以改到其他目录；GUI、CLI 和 MCP 必须使用同一个目录。

`notes.json` 形状：

```json
{
  "version": 1,
  "nextId": 3,
  "revision": 7,
  "notes": [
    {
      "id": 1,
      "title": "周末采购",
      "body": "咖啡豆、燕麦奶、柠檬",
      "color": "amber",
      "placement": "desktop",
      "archived": false,
      "deleted": false,
      "createdAt": 1798000000000,
      "updatedAt": 1798000000000,
      "window": { "x": 100, "y": 120, "width": 300, "height": 280 }
    }
  ]
}
```

颜色：`amber / sage / sky / rose / lilac`。显示位置：`desktop / float / hidden`。窗口字段是本地窗口恢复信息；两端使用各自平台的屏幕坐标，不跨平台迁移。

写入规则：同一目录内先上 `notes.lock` 文件锁，再写临时文件 `notes.json.tmp`，最后原子替换。`notes.json` 为空、损坏或版本不是 1 时，应用会报错且**不会覆盖**它，避免用默认值把数据写丢。非 Windows 平台写入 `0600` 权限。

## 构建与运行

### Windows

要求：Windows 10 1903+ / Windows 11 x64；Rust 1.92+（Tauri 2.13.1 的要求）；MSVC Build Tools；Microsoft Edge WebView2 Runtime；Node.js。

```powershell
node scripts/package-windows.mjs
```

产物：

- `build/windows-x64/soul-note.exe`
- `build/windows-x64/soul-note-cli.exe`
- `build/windows-x64/soul-note-mcp.exe`
- `build/windows-x64/README.txt`、`LICENSE`
- `dist/SoulNote-<版本>-windows-x64.zip`、`dist/SHA256SUMS-windows-x64`

直接运行 `build/windows-x64/soul-note.exe`。未签名、仅 x64；没有 MSI、ARM64 或自动更新。

### macOS

要求：macOS 14+、Xcode Command Line Tools（Swift 6 工具链）；Rust（构建 MCP helper）；Node.js（调用仓库根的 `tools/mac-sign.mjs`）。

```bash
swift test
bash scripts/build-app.sh
codesign --verify --strict --verbose=2 build/SoulNote.app
open build/SoulNote.app
```

`scripts/build-app.sh` 会：

- `swift build -c release`；
- `cargo build --release --locked` 构建 `mcp/` 里的 MCP helper；
- 组装 `build/SoulNote.app`，复制 CLI、MCP helper、`Info.plist` 和 MIT LICENSE；
- 用 `Resources/AppIcon-*.png` 通过 `iconutil` 生成 `.icns`（`.icns` 不入库）；
- 用 `node ../tools/mac-sign.mjs "$APP" --nested` 签名。它是本机签名；对外分发需要开发者证书、公证和重新授权。

macOS 版是菜单栏 App（`LSUIElement`）：没有 Dock 图标；托盘菜单提供「新建便签 / 打开管理器 / 退出」。

## 使用

- 管理器：左侧筛选；中间搜索和便签列表；右侧编辑。清空搜索、无便签、无匹配、归档为空、回收站为空都有对应空状态。
- 桌面便签：顶部拖动，右下角手柄缩放；右上角按钮打开管理器或菜单（新建、显示位置、归档、移到回收站）。
- 默认显示位置是 `desktop`；新建便签会出现在桌面层。管理器关闭只隐藏窗口；Windows 从托盘菜单「退出」，macOS 从菜单栏图标菜单「退出」。
- 归档、移到回收站后内容保留；恢复/取回后显示位置重置为 `hidden`，需要再选显示位置。

## CLI

两端命令与 JSON 约定一致。下面用 Windows 路径举例；macOS 把 `soul-note-cli.exe` 换成 `.app/Contents/MacOS/soul-note-cli`。

```powershell
soul-note-cli.exe status
soul-note-cli.exe list --filter all --query 咖啡
soul-note-cli.exe create --title "周末采购" --color amber --placement desktop
soul-note-cli.exe update 1 --title "周末采购（改）" --color rose --placement float
soul-note-cli.exe archive 1
soul-note-cli.exe unarchive 1
soul-note-cli.exe trash 1
soul-note-cli.exe restore 1
soul-note-cli.exe delete 1 --yes
soul-note-cli.exe get 1
soul-note-cli.exe --version
```

`--json` 是兼容开关；放在选项值之外时会被忽略，作为选项值（例如 `--title --json`）时按值保留。所有业务命令本来就输出 JSON。退出码：0 成功 / 1 业务或存储错误 / 2 用法错误。

成功命令的公共字段：

```json
{ "version": 1, "ok": true, "revision": 7, "counts": { "all": 1, "desktop": 1, "archived": 0, "trash": 0 } }
```

`status` 是报告应用版本、数据目录和计数的只读命令；它的 `version` 字段是应用版本字符串（例如 `"0.1.0"`），而其他报告的 `version` 是报告协议版本 `1`。失败形状：

```json
{ "version": 1, "ok": false, "error": { "code": "not-found", "message": "找不到便签 99" } }
```

## MCP

原生 helper 是一个独立的 stdio 进程（Rust，`rmcp = 3.10.0`），每次调用转化为一次本机 CLI 调用。它与 GUI 共用 `notes.json`，不在普通启动时启动，也不监听网络端口。

安装后路径：

- Windows：`build/windows-x64/soul-note-mcp.exe`
- macOS：`build/SoulNote.app/Contents/MacOS/soul-note-mcp`

客户端配置（把路径换成本机实际路径）：

```json
{
  "mcpServers": {
    "soul-note": {
      "command": "C:\\path\\to\\soul-note-mcp.exe",
      "args": ["--mcp-stdio"]
    }
  }
}
```

macOS 用 `.app` 内的路径，`command` 直接指向 helper。stdout 只输出协议，日志写 stderr。开发期可以用仓库内 `mcp/dev-bridge.mjs`（先构建原生 helper）：

```bash
node mcp/dev-bridge.mjs --list
node mcp/dev-bridge.mjs --mcp-stdio
```

仓库根 MCP 目前**不挂载**这个 helper（本项目的 `project.json` 没有声明 `entrypoints.mcpServer`），因此 `npm run contracts` 不依赖尚未构建的平台产物；开发期或最终用户都直接把客户端指向 helper 即可。

工具清单固定 10 个：

- `soulnote_list` / `soulnote_get` / `soulnote_status`
- `soulnote_create` / `soulnote_update`
- `soulnote_archive` / `soulnote_unarchive`
- `soulnote_trash` / `soulnote_restore` / `soulnote_delete`

永久删除必须先 `soulnote_trash`，并且 `confirm` 必须为 `true`；否则返回 `needs-confirm`，不删除任何内容。

## 验收

项目验收脚本不 import 根 kit/tools，自己写 `build/acceptance.json` 与本地历史：

```bash
cd /path/to/soul-space # 仓库根
npm ci
cd soul-note
node accept.mjs
# 或在仓库根：
npm run accept -- soul-note
```

它会检查：

- 当前平台的构建产物（Windows 便携目录与 zip；macOS `.app` 组件、Info.plist 与 codesign）；
- CLI 版本、`status`、`list`、错误 JSON；
- 真实 CLI 走一遍创建、查询、更新、归档/取回、回收站/恢复、删除未确认拒绝、确认删除；核对 `notes.json` 字段与权限；
- `soul-note-mcp --mcp-list` 与真实 stdio 客户端握手、`tools/list`、`status`、`create`、`list`、`trash`、`delete` 和 `confirm:false` 守卫；
- `mcp/dev-bridge.mjs --list` 与真实 stdio 转发；
- Windows 下用 WebView2 远端调试启动真实 release 应用，确认管理器页和桌面便签页都加载了种子便签，并验证管理器标题编辑落盘、便签窗口同步、CLI 外部新建同步与核心搜索/清除（没有交互式桌面时会明确记入 `skipped`，不冒充通过）。

Windows 的托盘菜单、多显示器、高 DPI、锁屏和多显示器层级，以及 macOS 的真机窗口交互仍需人工验收；`accept.mjs` 的 `manual` 数组会如实列出这些项。

### 当前验证状态

- Windows：Cargo/Rust 测试、GUI 构建、release 便携包、真实 CLI、真实 MCP stdio、真实 WebView2 页面加载与后续交互（管理器标题编辑落盘、便签窗口同步、CLI 外部同步、核心搜索/清除）已在本机运行验证（验收 8 项通过、0 跳过）；GitHub Actions 的 Windows job 也通过了 cargo test、打包与验收，但托管 runner 没有交互式桌面，`gui-webview` 项记入 `skipped`。项目验收见执行记录。
- macOS：Swift 源码已经写完；本仓库当前开发机是 Windows，没有本地 Swift 工具链，因此**未在本地编译**。GitHub Actions 的 `macos-latest` job 已通过 `swift test`、`scripts/build-app.sh`、codesign 校验和项目验收（7 项通过，`gui-webview` 1 项跳过）。**窗口交互仍需 macOS 14+ 真机人工验收**。
- 未验证：Windows ARM64、MSI、代码签名与 SmartScreen 信誉；macOS 公证与外部分发；多显示器/高 DPI 的窗口层级细节。

## 设计边界

不做：云同步、账号、协作、移动端；富文本、图片、附件、提醒；Linux/Android/iOS；自动更新、系统设置修改或管理员权限；遥测或网络请求。

原型用来验证信息架构和空/满/归档/回收站状态，位于 [`完整界面草稿 v1.html`](完整界面草稿%20v1.html)。真实应用使用系统原生窗口控件和系统明暗主题，不把网页原型当最终质感。

## 许可

MIT。见 [`LICENSE`](LICENSE)。
