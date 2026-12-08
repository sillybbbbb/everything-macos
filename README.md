# everything for macOS

> 开发预览（当前版本 `v1.3.0-preview`）：已在 Apple Silicon 实机验证本地与多 SMB 共享盘统一索引、文档正文检索、液态玻璃界面及独立定时任务；Intel 实机、其他 macOS 版本及重启/休眠唤醒流程仍待完整验证。

一个原生 macOS 文件与文档正文搜索工具，将本机个人文件夹与已连接的 SMB 共享盘统一纳入本机索引，支持毫秒级文件名检索、中文拼音首字母搜索以及可选的文档正文全文检索；与 Windows 版 Everything 无隶属关系。

## 主要特性

- **本地 + SMB 共享盘统一搜索**：自动发现已挂载的 SMB 共享盘，支持在「设置」中按盘名启停；离线共享盘保留历史索引缓存，重连后自动恢复。个人文件夹自动跳过 `Library`、缓存及 `node_modules` / `.git` / `.venv` / `DerivedData` 等开发目录。
- **原生液态玻璃界面**：在 macOS 26+ 启用原生 Liquid Glass 悬浮胶囊顶栏/底栏（`NSGlassEffectView` / `NSGlassEffectContainerView`），在 macOS 12–25 自动回退原生毛玻璃；配备彩色文件类型图标、来源胶囊标签、圆角玻璃悬停/选中行、主目录 `~/` 缩写及窗口位置记忆。
- **高效搜索语法**：
  - 多关键词同时匹配（空格分隔）
  - 中文拼音全拼与首字母（如输入 `gzbg` 匹配「工作报告」）
  - 路径限定（`path:2026` 或 `目录/词`）
  - 排除词（`-草稿`、`-path:备份`）
- **文档正文检索（SQLite FTS5 加速）**：点亮顶栏「正文」按钮即可同时检索文件名与文档正文，并在结果列表展示关键词高亮摘要。内置 SQLite FTS5 `trigram` 倒排索引与 150ms 输入防抖。
- **搜索历史、置顶收藏与文件操作**：
  - 点击搜索框直接弹出最近 **10 条** 搜索历史，支持一键复用与悬停单条删除
  - 右键支持「置顶收藏」（`★` 始终置顶），并自动记录最近打开文件
  - 支持右键「移到废纸篓…」或 `⌘⌫` 删除（本地优先移入废纸篓，不支持废纸篓的共享盘经二次确认后永久删除，并立即从列表移除）
  - 支持多选、`⌘C` 复制文件、拖拽到 Finder / 其他应用、空格键 Quick Look 预览
- **全键盘流操作**：全局快捷键（默认 `Control+Option+空格`）唤出 → 输入关键词 → `↓` / `Return` 切入列表 → `Space` 预览 / `Return` 打开 / `⌘C` 复制 / `⌘⌫` 删除 → `Esc` 逐级收起弹层、清空关键词或隐藏窗口；随时按 `⌘F` / `⌘L` 聚焦搜索框。

## 快速安装

1. 前往 [Releases](https://github.com/sillybbbbb/everything-macos/releases) 下载最新安装包（如 `everything-macos-1.3.0.zip`，内置 Apple Silicon + Intel 双架构，需 macOS 12 及以上）。
2. 解压后将 `everything.app` 拖入「应用程序」文件夹。
3. **首次打开放行**：安装包采用临时签名，未经过 Apple 开发者公证。首次打开若被 macOS 拦截，请前往 **系统设置 → 隐私与安全性** 底部点击「仍要打开」，或在终端执行一次：
   ```sh
   xattr -dr com.apple.quarantine /Applications/everything.app
   ```

## 使用说明

1. 首次运行会自动建立本机索引；如需索引 SMB 共享盘，先在 Finder 中连接共享盘，再点击搜索栏右侧 `⋯` →「刷新索引」。
2. 点击搜索框可展开历史下拉栏；右侧 `⋯` 菜单集中提供「刷新索引」「清空搜索历史」「清空最近打开」与「设置…」。
3. 菜单栏放大镜图标或 `⌘,` 可打开统一的「设置」窗口，调整全局快捷键、每日自动刷新时间（默认 12:30）、登录时启动及参与搜索的共享盘。
4. 文档打开优先使用 WPS；未安装 WPS 时使用系统默认应用。索引为快照，文件变动需等待定时刷新或手动点击「刷新索引」。

## 正文检索格式与依赖说明

- **内置直接解析（零额外办公软件依赖）**：`.pdf`（调用系统原生 `PDFKit`）、`.docx`、`.xlsx`、`.pptx`、`.xls`、`.et`（内置 `xlrd`）、`.txt`、`.md` / `.markdown`。
- **可选格式增强**：旧版二进制 `.doc`、`.wps`、`.ppt`、`.dps` 会按需调用本机已安装的 `antiword` 或 LibreOffice（`soffice`）；未安装时不会导致程序崩溃或影响其他格式的检索，仅在底部状态栏提示跳过异常项数。
- **Python 3 说明**：正文后台索引脚本依赖本机 `python3`（若全新 macOS 未安装命令行开发者工具，首次运行正文索引可能提示安装；不开启「正文」时文件名搜索完全不受影响）。

## 数据与隐私

所有数据均保存在本机，不上传任何信息：
- 索引、正文数据库（`content.sqlite3`）、扫描状态和错误日志：`~/Library/Application Support/EverythingMac/`
- 登录启动与每日定时刷新任务：`~/Library/LaunchAgents/`（可在「设置」中随时关闭）

## 从源码构建与测试

需要 macOS 12 或更高版本与 Xcode 命令行工具，无需第三方包管理器。在仓库根目录运行：

```sh
./scripts/build.sh
```

将在 `build/everything.app` 生成 Apple Silicon + Intel 双架构通用应用（临时签名）。运行全部测试：

```sh
python3 tests/test_indexer.py
python3 tests/test_search.py
python3 tests/test_content.py
```

测试仅在临时目录中模拟本地与共享盘数据，不访问真实个人文件。

## 许可证

MIT，见 [LICENSE](LICENSE)。内置的 `xlrd` 库遵循其 BSD 许可证（见 `Resources/content/vendor/xlrd-2.0.2.dist-info/LICENSE`）。
