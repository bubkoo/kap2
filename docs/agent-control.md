# Kap2 Agent Control Guide

Kap2 can list local windows, record a window for 1–60 seconds, and export a time range as MP4 or GIF. The CLI and MCP use the same app executable. Use the desktop app to record regions, displays, cameras, or USB devices, or to export in other formats.

## Enable access and discover commands

1. Install Kap2 and enable **Allow Local Agent Access** in its menu bar menu. It is off by default.
2. Grant Kap2 access in macOS **Privacy & Security → Screen & System Audio Recording**, then reopen the app if prompted.
3. Run commands or start MCP under the same macOS account. Kap2 can start its menu bar instance on the first request that needs the desktop service.

~~~sh
kap2=/Applications/Kap2.app/Contents/MacOS/kap2
"$kap2" schema --json
~~~

`schema` works before access is granted. It returns `schema_version` and `commands`. Each entry includes the CLI command name (`command`), its `usage`, and the `mcp` tool description and input schema returned by MCP `tools/list`.

## CLI workflow

~~~sh
"$kap2" targets --json
~~~

Set `target_id` to the ID of the window you want to record. Window IDs typically expire after two minutes. List windows again if a window closes or changes.

~~~sh
"$kap2" record --target "$target_id" --duration 15s --json
~~~

The command waits for the original to be saved by default. Open the MP4 at `path` in the JSON response, or use the returned `asset_id` below to export from the 1-second mark to the 4-second mark.

~~~sh
"$kap2" export --asset "$asset_id" --format mp4 --start-ms 1000 --end-ms 4000 --json
~~~

Exports go to `~/Movies/Kap2/Exports`. Read `path` from the response for the exact location. Omit `--start-ms` to start at the beginning and `--end-ms` to export through the end.

## MCP configuration and tools

To register the server with Codex, run `codex mcp add kap2 -- /Applications/Kap2.app/Contents/MacOS/kap2 --mcp` and open a new session. Clients that accept an `mcpServers` configuration can use this JSON.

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

When migrating from an older version, point `command` at the main app executable and set the arguments to `--mcp`.

| Operation | CLI | MCP tool |
| --- | --- | --- |
| List windows | `targets` | `kap2_list_windows` |
| Start recording | `record` | `kap2_start_recording` |
| Get recording status | `recording RECORDING_ID` | `kap2_get_recording` |
| Stop early and save | `stop RECORDING_ID` | `kap2_stop_recording` |
| Start export | `export` | `kap2_export_asset` |
| Get export status | `export-status JOB_ID` | `kap2_get_export` |
| Cancel export | `cancel-export JOB_ID` | `kap2_cancel_export` |

MCP returns a job immediately when recording or export starts. Read `structuredContent.targets`, `structuredContent.recording`, or `structuredContent.export` as appropriate, and use `recording_id` or `job_id` to query the job. Results include `path` when a file is available. CLI status queries return the job object directly.

## Status, retries, and errors

- Use `--no-wait` with CLI `record` and `export` to get an ID immediately. Recording ends in `saved`, `failed`, or `interrupted`. Export ends in `completed`, `canceled`, `failed`, or `interrupted`. If waiting times out, continue querying the same ID.
- Generate a UUID before making the request and pass it as `--request-id` in the CLI or `request_id` in MCP. Retrying with the same ID and parameters returns the existing job. Reusing the ID with different parameters returns `REQUEST_CONFLICT`.
- For automated handling, read `error.code` from the error object or `error_code` from the job. MCP puts the error object in `structuredContent.error`. CLI command errors return JSON and a nonzero exit status.

| Error code | What to do |
| --- | --- |
| `AGENT_ACCESS_DISABLED` | Enable **Allow Local Agent Access** in the Kap2 menu. |
| `PERMISSION_REQUIRED` | Check screen recording access for the installed copy of Kap2. |
| `APP_UNAVAILABLE`, `CONNECTION_FAILED` | Confirm that the desktop app can launch, then retry with the same request ID. |
| `TARGET_UNAVAILABLE` | List windows again and select the corresponding target. |
| `BUSY` | Wait for desktop recording, saving, or the current Agent export to finish, then retry. |
| `INDEX_PENDING` | Read the saved file at `path`. For export, query again to see whether `asset_id` is available. |
| `INVALID_RANGE` | Use whole milliseconds within the source duration, with the end after the start. |
