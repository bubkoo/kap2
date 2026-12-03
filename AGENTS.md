# Kap2 仓库指引

## 接手任务

1. 在当前工作区运行 `git status --short --branch`，查看相关文件的 diff。已有改动可能属于另一项任务。
2. 按下表从用户实际使用的入口追到状态或数据的所有者，再看对应的验证。关键设计及其理由见[架构与开发说明](docs/architecture.md)。
3. 用用户能观察到的结果定义完成条件。修复行为问题时，先找能复现现象的最小路径。

## 找代码

| 改动 | 入口 |
| --- | --- |
| 偏好设置、插件配置、翻译 | [App.tsx](src/App.tsx)、[PluginPreferences.tsx](src/PluginPreferences.tsx)、[src/locales](src/locales)、[AppOptions.swift](src-tauri/native/AppOptions.swift) |
| 桌面启动、Tauri 命令与原生事件 | [lib.rs](src-tauri/src/lib.rs) |
| 菜单栏、选区、录制状态与写盘 | [RecorderMenu.swift](src-tauri/native/RecorderMenu.swift)、[RegionPicker.swift](src-tauri/native/RegionPicker.swift)、[Recorder.swift](src-tauri/native/Recorder.swift)、[RecordingService.swift](src-tauri/native/RecordingService.swift) |
| 编辑、导出与历史 | [Editor.swift](src-tauri/native/Editor.swift)、[VideoExport.swift](src-tauri/native/VideoExport.swift)、[ExportHistory.swift](src-tauri/native/ExportHistory.swift)、[RecordingLibrary.swift](src-tauri/native/RecordingLibrary.swift) |
| Agent 命令、CLI 与 MCP | [ControlCommands.swift](src-tauri/control/ControlCommands.swift)、[ControlProtocol.swift](src-tauri/control/ControlProtocol.swift)、[Kap2CLI.swift](src-tauri/control/Kap2CLI.swift)、[Kap2MCP.swift](src-tauri/control/Kap2MCP.swift) |
| 本机 Agent 授权与任务 | [AgentControl.swift](src-tauri/native/AgentControl.swift)、[AgentExports.swift](src-tauri/native/AgentExports.swift) |

## 改动约定

- 桌面、CLI 和 MCP 共用录制和导出服务。在桌面进程校验 Agent 授权和录屏权限。运行时命令示例见 [Agent 调用指南](docs/agent-control.md)。
- 变更 Agent 命令时检查 `kap2 --help`、`kap2 schema --json` 和 MCP `tools/list`。已有命令名、JSON 字段和错误码属于客户端契约。
- 界面文案更新 `src/locales/en.json` 和 `src/locales/zh-Hans.json`。CLI 与 MCP 的机器字段和错误码保持稳定。
- `src-tauri/native/` 中的 Swift 文件同时进入 App 构建和原生测试。修改控制客户端源码时核对 `src-tauri/control/Package.swift` 和 `src-tauri/build.rs` 中的输入。

## 验证与交接

| 修改范围 | 验证 |
| --- | --- |
| TypeScript 或翻译 | `npm ci` 后运行 `npm run check` |
| 录制状态、历史、恢复、授权或媒体导出 | `npm run verify:native`，与 [macOS CI](.github/workflows/macos.yml) 使用同一入口 |
| Rust | `cargo fmt --manifest-path src-tauri/Cargo.toml --check` |
| 原生代码或 Agent 入口 | `bash scripts/package-macos.sh local`，再从成品运行 `npm run check:agent -- /path/to/kap2 --offline` |
| 录屏权限、真实录制或安装行为 | 使用专用窗口或账户，记录验收包和环境 |

提交说明和 PR 记录改动理由、实际验证及仍待验证的场景。影响多个模块的长期决定补到架构文档。分支进度和待办以 Git 与 PR / Issue 的记录为准。
