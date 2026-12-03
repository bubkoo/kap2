# Kap2 Repository Guide

## Starting a task

1. Run `git status --short --branch` in the current checkout and inspect the relevant diffs. Existing changes may belong to another task.
2. Start at the user-facing entry point, follow it to the code that owns the state or data, and read the relevant checks. See the [architecture guide](docs/architecture.md) for design constraints and their rationale.
3. Define completion through an observable result. For a behavior fix, find the smallest path that reproduces the problem.

## Code map

| Area | Entry points |
| --- | --- |
| Preferences, plugin settings, and translations | [App.tsx](src/App.tsx), [PluginPreferences.tsx](src/PluginPreferences.tsx), [src/locales](src/locales), [AppOptions.swift](src-tauri/native/AppOptions.swift) |
| Desktop startup, Tauri commands, and native events | [lib.rs](src-tauri/src/lib.rs) |
| Menu bar, selection, recording state, and writing | [RecorderMenu.swift](src-tauri/native/RecorderMenu.swift), [RegionPicker.swift](src-tauri/native/RegionPicker.swift), [Recorder.swift](src-tauri/native/Recorder.swift), [RecordingService.swift](src-tauri/native/RecordingService.swift) |
| Editing, export, and history | [Editor.swift](src-tauri/native/Editor.swift), [VideoExport.swift](src-tauri/native/VideoExport.swift), [ExportHistory.swift](src-tauri/native/ExportHistory.swift), [RecordingLibrary.swift](src-tauri/native/RecordingLibrary.swift) |
| Agent commands, CLI, and MCP | [ControlCommands.swift](src-tauri/control/ControlCommands.swift), [ControlProtocol.swift](src-tauri/control/ControlProtocol.swift), [Kap2CLI.swift](src-tauri/control/Kap2CLI.swift), [Kap2MCP.swift](src-tauri/control/Kap2MCP.swift) |
| Local Agent access and jobs | [AgentControl.swift](src-tauri/native/AgentControl.swift), [AgentExports.swift](src-tauri/native/AgentExports.swift) |

## Contribution guidelines

- Write default repository documentation and code comments in English. Keep localized UI copy and test fixtures in their intended languages.
- The desktop app, CLI, and MCP share recording and export services. Check Agent Access and screen recording permission in the desktop process. See the [Agent Control Guide](docs/agent-control.md) for command examples.
- When changing Agent commands, check `kap2 --help`, `kap2 schema --json`, and MCP `tools/list`. Command names, JSON fields, and error codes are client contracts.
- Update `src/locales/en.json` and `src/locales/zh-Hans.json` together for UI copy. Keep CLI and MCP machine-readable fields and error codes stable.
- Swift files in `src-tauri/native/` go into both the app build and native tests. For control client source changes, check the inputs in `src-tauri/control/Package.swift` and `src-tauri/build.rs`.

## Verification and handoff

| Change | Verification |
| --- | --- |
| TypeScript or translations | Run `npm ci` and `npm run check` |
| Recording state, history, recovery, authorization, or export | `npm run verify:native`, the same entry point used by [macOS CI](.github/workflows/macos.yml) |
| Rust | `cargo fmt --manifest-path src-tauri/Cargo.toml --check` |
| Native code or Agent entry points | `bash scripts/package-macos.sh local`, then `npm run check:agent -- /path/to/kap2 --offline` against the packaged executable |
| Screen recording permission, live capture, or installation | Use a dedicated window or account and record the tested build and environment |

Record the rationale, checks you ran, and scenarios still to verify in the commit or PR. Add lasting decisions that affect several modules to the architecture guide. Use Git, PRs, and issues to track branch progress and follow-up work.
