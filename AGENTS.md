# Kap2 Repository Guide

## Starting a task

1. Run `git status --short --branch` in the current checkout and inspect the relevant diffs. Existing changes may belong to another task.
2. Start at the user-facing entry point, follow it to the code that owns the state or data, and read the relevant checks. See the [architecture guide](docs/architecture.md) for design constraints and their rationale.
3. Define completion through an observable result. For a behavior fix, find the smallest path that reproduces the problem.

## Code map

| Area | Entry point and state owner |
| --- | --- |
| Preferences, plugins, and translations | [App.tsx](src/App.tsx), [SettingsStore.swift](src-tauri/native/Preferences/SettingsStore.swift), [Plugins](src-tauri/native/Plugins), [src/locales](src/locales) |
| Startup, reopen, menu bar, and native events | [lib.rs](src-tauri/src/lib.rs), [WindowPresentation.swift](src-tauri/native/Desktop/WindowPresentation.swift), [RecorderMenu.swift](src-tauri/native/Desktop/RecorderMenu.swift) |
| Selection, recording, and recovery | [Recorder.swift](src-tauri/native/Recording/Recorder.swift), [RegionPicker.swift](src-tauri/native/Recording/RegionPicker.swift), [RecordingService.swift](src-tauri/native/Recording/RecordingService.swift), [RecordingRecovery.swift](src-tauri/native/Recording/RecordingRecovery.swift) |
| Editor windows and timeline | [EditorWindows.swift](src-tauri/native/Editing/EditorWindows.swift), [Editor.swift](src-tauri/native/Editing/Editor.swift), [TimelineEditing.swift](src-tauri/native/Editing/TimelineEditing.swift) |
| Export progress, cancellation, and output | [DesktopExport.swift](src-tauri/native/Export/DesktopExport.swift), [ExportService.swift](src-tauri/native/Export/ExportService.swift), [VideoExport.swift](src-tauri/native/Export/VideoExport.swift) |
| Recording and export history | [History](src-tauri/native/History) holds the two stores and their windows |
| CLI and MCP commands | [ControlCommands.swift](src-tauri/control/ControlCommands.swift), [ControlProtocol.swift](src-tauri/control/ControlProtocol.swift), [Kap2CLI.swift](src-tauri/control/Kap2CLI.swift), [Kap2MCP.swift](src-tauri/control/Kap2MCP.swift) |
| Local Agent access and jobs | [AgentControl.swift](src-tauri/native/Agent/AgentControl.swift), [AgentExports.swift](src-tauri/native/Agent/AgentExports.swift) |

## Contribution guidelines

- Write default repository documentation and code comments in English. Keep localized UI copy and test fixtures in their intended languages.
- The desktop app, CLI, and MCP share recording and export services. Check Agent Access and screen recording permission in the desktop process. See the [Agent Control Guide](docs/agent-control.md) for command examples.
- When changing Agent commands, check `kap2 --help`, `kap2 schema --json`, and MCP `tools/list`. Command names, JSON fields, and error codes are client contracts.
- Update `src/locales/en.json` and `src/locales/zh-Hans.json` together for UI copy. Keep CLI and MCP machine-readable fields and error codes stable.
- Swift files in `src-tauri/native/` and its subdirectories go into both the app build and native tests. For control client source changes, check the inputs in `src-tauri/control/Package.swift` and `src-tauri/build.rs`.

## Verification and handoff

| Change | Focused check |
| --- | --- |
| TypeScript or translations | Run `npm ci` and `npm run check` |
| Settings or migration | `npm run verify:native -- --swift-filter SettingsTests` |
| Recording state | `npm run verify:native -- --swift-filter RecordingServiceTests` |
| Agent Access | `npm run verify:native -- --swift-filter AgentAccessTests` |
| Recovery or segment joining | `python3 scripts/verify-recording-recovery.py` or `python3 scripts/verify-recording-join.py` |
| Timeline math and edits | `npm run verify:native -- --swift-filter TimelineEditingTests` |
| Export state, output, or cancellation | `npm run verify:native -- --swift-filter ExportServiceTests` |
| Export window sizing | `npm run verify:native -- --swift-filter ExportResultLayoutTests` |
| History files, editor launch, or window routing | `npm run verify:native -- --desktop-windows` |
| Rust | `cargo fmt --manifest-path src-tauri/Cargo.toml --check` |
| Packaged native code or Agent entry points | `bash scripts/package-macos.sh local` then `npm run check:agent -- /path/to/kap2 --offline` against the packaged executable |
| Screen recording permission, live capture, or installation | Use a dedicated window or account and record the tested build and environment |

Run `npm run verify:native` for the full native suite used by [macOS CI](.github/workflows/macos.yml). Use the desktop flag for native window interactions on a logged-in Mac.

Record the rationale, checks you ran, and scenarios still to verify in the commit or PR. Add lasting decisions that affect several modules to the architecture guide. Use Git, PRs, and issues to track branch progress and follow-up work.
