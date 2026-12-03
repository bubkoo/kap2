# Kap2 架构与开发

Kap2 用 Tauri 和 React 显示偏好设置，用 AppKit 实现菜单栏、选区、编辑器和历史。ScreenCaptureKit 负责屏幕采集，AVFoundation 和 ImageIO 负责录制写盘与常用格式导出。

~~~mermaid
flowchart LR
    Settings["React 偏好设置"] --> Tauri["Tauri / Rust"]
    Tauri --> Options["原生偏好设置"]

    CLI["kap2 CLI"] --> Client["ControlClient"]
    MCP["kap2 --mcp"] --> Client
    Client -->|同一用户的 Unix socket| Server["ControlServer"]
    Server --> Agent["AgentControl"]

    Desktop["菜单栏和原生窗口"] --> Recorder["Recorder"]
    Recorder --> Recording["RecordingService"]
    Agent --> Recording
    Recording --> Library["RecordingRecovery / RecordingLibrary"]
    Agent --> ExportJobs["AgentExports"]
    ExportJobs --> VideoExport["VideoExport"]
    Desktop --> Editor["Editor"]
    Editor --> VideoExport
    Editor --> History["ExportHistory"]
    ExportJobs --> History
~~~

## 入口与职责

| 位置 | 职责 |
| --- | --- |
| [src-tauri/src/lib.rs](../src-tauri/src/lib.rs) | 主程序有参数时在初始化桌面和单实例逻辑前进入 Swift 命令行。无参数启动桌面。 |
| [src-tauri/control](../src-tauri/control) | CLI 负责参数与等待策略，MCP 负责 stdio 与工具调用。`ControlCommands.swift` 统一命令帮助、离线发现和 MCP 输入描述，`ControlProtocol.swift` 定义 IPC 消息。 |
| [ControlServer.swift](../src-tauri/native/ControlServer.swift) 与 [AgentControl.swift](../src-tauri/native/AgentControl.swift) | socket 的读写和同用户检查由服务端处理。桌面主线程检查 Agent 开关、录屏权限和任务状态，再调用录制或导出服务。 |
| [RecordingService.swift](../src-tauri/native/RecordingService.swift) | 管理录制生命周期、分段与自动停止。桌面和 Agent 共用恢复记录与录制历史。 |
| [VideoExport.swift](../src-tauri/native/VideoExport.swift) 与 [AgentExports.swift](../src-tauri/native/AgentExports.swift) | 共用媒体编码与文件发布。Agent 导出管理请求 ID、裁剪范围和任务状态，完成后记录到导出历史。 |

Swift 通过 [build.rs](../src-tauri/build.rs) 链接到主程序。App 构建和 [SwiftPM 原生测试](../src-tauri/Package.swift) 都从 `src-tauri/native/` 收集 Swift 文件。`ControlProtocol.swift` 和 `ControlSocket.swift` 同时用于桌面库和控制客户端。客户端的 MCP SDK 依赖由 [SwiftPM](../src-tauri/control/Package.swift) 和锁文件管理。

## 关键设计约束

- **录制只由一个服务推进。** [RecordingService](../src-tauri/native/RecordingService.swift) 持有录制会话，处理采集开始、分段结束和落盘。系统回调可能晚到，所以处理回调前核对会话和分段 ID。改动暂停、停止或丢弃时，沿这条路径验证状态和文件。
- **恢复日志是断点依据。** [RecordingRecovery](../src-tauri/native/RecordingRecovery.swift) 先记录发布尝试及文件身份，再独占发布成片。完成状态持久化之后才能清理已处理的分段。若进程在中间退出，下次启动可凭文件身份核对发布结果。变更日志或历史格式时，保留旧数据的读取和恢复路径。
- **文件发布与任务状态分别有所有者。** [VideoExport](../src-tauri/native/VideoExport.swift) 在目标卷暂存并原子发布。编辑器和 Agent 导出服务负责更新任务与历史。改动取消时，要覆盖发布前取消、发布后状态以及已有目标文件这三种情形。
- **授权和兼容性由桌面服务兜底。** CLI 与 MCP 可以共用桌面业务，但授权由应用所在的 macOS 用户和 [AgentControl](../src-tauri/native/AgentControl.swift) 校验。保持命令名、JSON 字段和错误码的稳定，使用当前构建的 App 验证打包后的契约。

改变这些边界时，在这里补充理由和兼容性影响。将任务进度和验收结果记录在对应 PR 或 Issue。

## 构建和验收

从仓库根目录运行，最后一条命令使用本仓库构建的 App。

~~~sh
npm ci
npm run check
npm run verify:native
bash scripts/package-macos.sh local
npm run check:agent -- src-tauri/target/release/bundle/macos/kap2.app/Contents/MacOS/kap2 --offline
~~~

`verify:native` 和 [macOS CI](../.github/workflows/macos.yml) 共用 [脚本](../scripts/verify-native.py)。它在临时目录生成合成素材，覆盖录制状态、Agent Access、恢复、分段合并、历史、裁剪和导出取消。Apple Silicon 上的 Command Line Tools 26.2 通过脚本自动补齐 Swift Testing 的框架与宏路径。

在已登录的 Mac 桌面运行 `npm run verify:native -- --desktop-windows`，可用独立测试包检查后台与前台重开、打开视频时收起选区或权限引导、最小化后恢复原编辑窗口，以及切换整屏后保留用户选择。重开用例覆盖原生入口和 Launch Services，测试使用合成视频与独立的历史目录。

成品验证分两层。`check:agent --offline` 检查 CLI 帮助、JSON 契约和 MCP 握手。`bash scripts/verify-dmg-install.sh` 从 DMG 复制并启动 App。CI 还用 `verify:native -- --fixture-out <file>` 为 `verify-dmg-install.sh agent <file>` 生成素材，在专用账户验证 Agent Access 的默认拒绝、授权和撤权。实际录屏授权、窗口捕获和设备接入应在目标 Mac 上用测试窗口和设备验收。

界面翻译从 [src/locales](../src/locales) 生成 WebView 与原生的语言资源。更新两个语言文件后运行 `npm run check` 检查键和占位符。改过原生资源后，也可用 `python3 scripts/verify-localizations.py <app.bundle>` 检查打包结果。

## 本机安装与发行

- `bash scripts/install-local.sh` 构建、安装并启动 Kap2。`--reuse` 复用这个 checkout 上次构建的 App。本机默认 ad hoc 签名，也可用 `APPLE_SIGNING_IDENTITY` 指定钥匙串中的签名身份。签名要求改变时，macOS 可能重新请求录屏权限。
- `bash scripts/package-macos.sh preview` 构建并检查 Apple Silicon App 与 DMG。DMG 位于 `src-tauri/target/release/bundle/dmg`。
- 需要发布私有预览版时，在 [macOS 工作流](../.github/workflows/macos.yml) 手动选择 `main`，启用 **Publish the validated DMG as a private prerelease**，并填写与 App 配置一致的版本。工作流发布通过安装、启动与 Agent Access 检查的 DMG，预览标签为 `v<version>-preview.<run-id>`。预览版使用临时签名，首次启动时 macOS 可能要求确认。
- 正式发行在 GitHub Secrets 中配置 `APPLE_SIGNING_IDENTITY`、`APPLE_CERTIFICATE`（Base64 的 P12）、`APPLE_CERTIFICATE_PASSWORD`、`APPLE_API_KEY`、`APPLE_API_ISSUER` 和 `APPLE_API_KEY_P8`。与 [App 版本](../src-tauri/tauri.conf.json) 相符的版本标签触发签名、公证、DMG 验证和私有仓库发行。分发前在 Apple Silicon Mac 上验证首次安装与升级。
