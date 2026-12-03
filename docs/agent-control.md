# Kap2 Agent 调用指南

Kap2 提供本机窗口枚举、1–60 秒窗口视频录制，以及 MP4 和 GIF 的时间裁剪导出。CLI 与 MCP 使用同一个 App 可执行文件。区域、全屏、相机、USB 设备与其他导出格式可在桌面操作。

## 启用和探测

1. 安装 Kap2，在菜单栏菜单勾选 **Allow Local Agent Access**。该开关默认关闭。
2. 在 macOS **隐私与安全性 → 屏幕与系统音频录制**中授权 Kap2，按系统提示重新打开 App。
3. 使用同一个 macOS 用户运行命令或启动 MCP。第一次执行需要桌面服务的请求时，Kap2 可以自动打开菜单栏实例。

~~~sh
kap2=/Applications/Kap2.app/Contents/MacOS/kap2
"$kap2" schema --json
~~~

`schema` 可在授予权限前调用。它输出 `schema_version` 和 `commands`。每项包含 CLI 命令名 `command`、用法 `usage`，以及与 MCP `tools/list` 一致的 `mcp` 工具描述和输入 Schema。

## CLI 工作流

~~~sh
"$kap2" targets --json
~~~

从结果选择要录制窗口的 `target_id`，填入 `target_id` 变量，再执行录制。窗口 ID 通常有效 2 分钟，窗口关闭或改变时重新枚举。

~~~sh
"$kap2" record --target "$target_id" --duration 15s --json
~~~

默认等待到原片保存。取返回 JSON 的 `path` 读取 MP4，或把 `asset_id` 填入下方变量，导出原片第 1 到第 4 秒。

~~~sh
"$kap2" export --asset "$asset_id" --format mp4 --start-ms 1000 --end-ms 4000 --json
~~~

转换后的文件在 `~/Movies/Kap2/Exports`。读取命令返回的 `path` 取得实际位置。省略 `--start-ms` 从头开始，省略 `--end-ms` 到原片末尾。

## MCP 配置和工具

Codex 用 `codex mcp add kap2 -- /Applications/Kap2.app/Contents/MacOS/kap2 --mcp` 添加服务，再开一个会话。接受 `mcpServers` 配置的客户端可使用以下 JSON。

~~~json
{
  "mcpServers": {
    "kap2": {
      "command": "/Applications/Kap2.app/Contents/MacOS/kap2",
      "args": ["--mcp"]
    }
  }
}
~~~

从旧版迁移时，把 command 改为 App 的主可执行文件，把参数改为 `--mcp`。

| 操作 | CLI | MCP 工具 |
| --- | --- | --- |
| 列出窗口 | `targets` | `kap2_list_windows` |
| 开始录制 | `record` | `kap2_start_recording` |
| 查询录制 | `recording RECORDING_ID` | `kap2_get_recording` |
| 提前停止并保存 | `stop RECORDING_ID` | `kap2_stop_recording` |
| 开始导出 | `export` | `kap2_export_asset` |
| 查询导出 | `export-status JOB_ID` | `kap2_get_export` |
| 取消导出 | `cancel-export JOB_ID` | `kap2_cancel_export` |

MCP 的开始录制和开始导出会立即返回任务。读取 `structuredContent.targets`、`structuredContent.recording` 或 `structuredContent.export`，并用 `recording_id` 或 `job_id` 查询。有文件可用时会返回 `path`。CLI 的任务查询直接返回任务对象。

## 状态、重试和错误

- CLI 的 `record` 和 `export` 可加 `--no-wait` 立即获得 ID。录制终态为 `saved`、`failed` 或 `interrupted`。导出终态为 `completed`、`canceled`、`failed` 或 `interrupted`。等待超时后继续查询同一个 ID。
- 请求发出前可生成 UUID，通过 CLI 的 `--request-id` 或 MCP 的 `request_id` 提供。用相同 ID 和相同参数重试会返回已有任务。用同一 ID 发不同参数会返回 `REQUEST_CONFLICT`。
- 程序化处理时读取错误对象的 `error.code` 或任务里的 `error_code`。MCP 的错误对象在 `structuredContent.error`。CLI 的命令错误会返回非零退出码和 JSON。

| 错误码 | 处理 |
| --- | --- |
| `AGENT_ACCESS_DISABLED` | 在 Kap2 菜单中开启 **Allow Local Agent Access**。 |
| `PERMISSION_REQUIRED` | 检查已安装的 Kap2 是否有录屏权限。 |
| `APP_UNAVAILABLE`、`CONNECTION_FAILED` | 确认本机桌面实例可以启动，随后使用相同请求 ID 重试。 |
| `TARGET_UNAVAILABLE` | 重新枚举窗口并选择对应目标。 |
| `BUSY` | 等待桌面录制、保存或当前 Agent 导出结束，再重试。 |
| `INDEX_PENDING` | 可读取已经保存的 `path`。需要导出时再查询是否已有 `asset_id`。 |
| `INVALID_RANGE` | 使用整数毫秒，确保范围位于原片时长内且结束晚于起点。 |
