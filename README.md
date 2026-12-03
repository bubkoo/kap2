# Kap2

Kap2 是一款 macOS 菜单栏录屏工具，支持录制区域、窗口、全屏、相机和 USB 设备。录完可直接裁剪时间、调整尺寸和帧率，并导出视频或动图。Agent 可通过同一个 `kap2` 可执行文件列出窗口、录制和导出。

接手仓库开发从 [AGENTS.md](AGENTS.md) 开始。它指向代码所有者、改动约束和各类验证。[架构与开发说明](docs/architecture.md)记录这些边界为何存在。

## 安装和录制

需要 Apple Silicon 和 macOS 15 或更新版本。仓库成员可在 [macOS CI](https://github.com/bubkoo/kap2/actions/workflows/macos.yml) 下载 `Kap2-macOS-arm64-preview`，打开其中的 DMG 并将 Kap2 拖到 Applications。也可以从源码运行 `bash scripts/install-local.sh` 安装。

1. 点击菜单栏中的 Kap2 或按 `⌥⇧R`，按提示授予录屏权限。
2. 选择录制区域、窗口或屏幕，点击红色录制按钮。桌面倒计时默认开启，时长为 3 秒。
3. 点击菜单栏图标停止，原片保存在 `~/Movies/Kap2`，编辑器会自动打开。

设置支持跟随系统、英文和简体中文。选择语言后重新打开 Kap2。相机和 USB 录制、音频、导出、插件与恢复见[桌面使用指南](docs/desktop.md)。

AV1、WebM 和 APNG 导出使用单独安装的 FFmpeg。安装方式和编码器要求见[导出说明](docs/desktop.md#edit-and-export)。

## 通过 CLI 或 MCP 调用 Kap2

先打开 Kap2 菜单中的 **Allow Local Agent Access**，并在系统设置中授权 Kap2 录屏。调用方需在同一个 macOS 用户下运行。下面以安装在 `/Applications/Kap2.app` 为例。

~~~sh
kap2=/Applications/Kap2.app/Contents/MacOS/kap2
"$kap2" schema --json
"$kap2" targets --json
~~~

在 Codex 中启用 MCP 后，新开的会话可以发现 Kap2 的工具。

~~~sh
codex mcp add kap2 -- "$kap2" --mcp
~~~

[Agent 调用指南](docs/agent-control.md)包含录制指定窗口、按时间裁剪导出、状态查询、重试及其他 MCP 客户端的配置。

## 开发和验证

安装 Node.js 22、Rust 和 Swift 6 工具链。构建使用 macOS 26.2 SDK，CI 固定 Node.js 22.17、Rust 1.93 和 Xcode 26.2。媒体回归额外需要 Python 3、`ffmpeg` 和 `ffprobe`。

~~~sh
npm ci
npm run check
npm run tauri dev
~~~

| 目标 | 命令 |
| --- | --- |
| 检查 TypeScript 和翻译 | `npm run check` |
| 回归录制、恢复、历史、授权和导出 | `npm run verify:native` |
| 构建并校验本地 App | `bash scripts/package-macos.sh local` |
| 检查成品的 CLI 契约和 MCP 握手 | `npm run check:agent -- src-tauri/target/release/bundle/macos/kap2.app/Contents/MacOS/kap2 --offline` |
| 安装并启动本机版本 | `bash scripts/install-local.sh` |

`verify:native` 与 macOS CI 共用测试流程，自动生成媒体夹具。安装、系统授权和真实录制的验收入口见[架构与开发说明](docs/architecture.md#构建和验收)。
