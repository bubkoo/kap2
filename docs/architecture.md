# Kap2 Architecture and Development

Kap2 uses Tauri and React for Preferences and AppKit for the menu bar, selection tools, editor, and history. ScreenCaptureKit captures the screen. AVFoundation and ImageIO write recordings and handle common export formats.

~~~mermaid
flowchart LR
    Settings["React Preferences"] --> Tauri["Tauri / Rust"]
    Tauri --> Options["Native Preferences"]
    Options --> SettingsFile["Versioned user settings"]

    CLI["kap2 CLI"] --> Client["ControlClient"]
    MCP["kap2 --mcp"] --> Client
    Client -->|Same-user Unix socket| Server["ControlServer"]
    Server --> Agent["AgentControl"]

    Desktop["Menu bar and native windows"] --> Recorder["Recorder"]
    Recorder --> Recording["RecordingService"]
    Agent --> Recording
    Recording --> Library["RecordingRecovery / RecordingLibrary"]
    Recorder --> Editors["EditorWindows"]
    Editors --> Editor["Editor"]
    Editor --> Timeline["Editor timeline"]
    Timeline --> Frames["Visible thumbnail cache"]
    Editor --> DesktopExport["DesktopExport"]
    Agent --> AgentExports["AgentExports"]
    DesktopExport --> Exports["ExportService"]
    AgentExports --> Exports
    Exports --> VideoExport["VideoExport"]
    Exports --> History["ExportHistory"]
~~~

## Entry points and responsibilities

| Location | Responsibility |
| --- | --- |
| [src-tauri/src/lib.rs](../src-tauri/src/lib.rs) | With arguments, the executable enters the Swift CLI before initializing the desktop or single-instance handling. With no arguments, it starts the desktop app. |
| [src-tauri/control](../src-tauri/control) | The CLI handles arguments and waiting. MCP handles stdio and tool calls. `ControlCommands.swift` defines command help, offline discovery, and MCP inputs. `ControlProtocol.swift` defines IPC messages. |
| [src-tauri/native/Agent](../src-tauri/native/Agent) | The socket server checks the client's macOS account. AgentControl checks local consent and screen capture permission before listing or recording windows. AgentExports validates the recording's identity, request ID, and time range. |
| [src-tauri/native/Desktop](../src-tauri/native/Desktop) | The menu bar and shared AppKit controls live here. WindowPresentation handles application reopen and switches back to menu-bar mode when regular windows close. |
| [src-tauri/native/Recording](../src-tauri/native/Recording) | Recorder routes selection and file-open events. RecordingService advances the session and its segments. RecordingRecovery owns the crash recovery journal. |
| [src-tauri/native/Editing](../src-tauri/native/Editing) | EditorWindows owns one editor per recording ID. Editor owns the current playback, timeline, and export selection. |
| [src-tauri/native/Export](../src-tauri/native/Export) | DesktopExport runs edit and share plugins and hands off to the selected destination. ExportService owns active jobs, progress, cancellation, and history updates. VideoExport encodes and publishes media. |
| [src-tauri/native/History](../src-tauri/native/History) | RecordingLibrary owns recording entries and saved edit settings. ExportHistory owns persisted export records. Each history window owns its visible entries and file checks. |
| [src-tauri/native/Preferences](../src-tauri/native/Preferences) and [Plugins](../src-tauri/native/Plugins) | SettingsStore owns the versioned preferences. AppOptions exposes those values to the desktop and Tauri. KapPlugins owns plugin configuration and host processes. |

[build.rs](../src-tauri/build.rs) links Swift into the main executable. The app build, [SwiftPM tests](../src-tauri/Package.swift), and [localization checker](../scripts/localizations.mjs) recursively discover files under `src-tauri/native/`. Standalone verification scripts resolve the files they compile through [native_sources.py](../scripts/native_sources.py). Keep source basenames unique for those lookups. The desktop library and the control client share `ControlProtocol.swift` and `ControlSocket.swift`. [SwiftPM](../src-tauri/control/Package.swift) and its lockfile manage the MCP SDK dependency.

## Design constraints

- **One service advances the recording.** [RecordingService](../src-tauri/native/Recording/RecordingService.swift) owns the session, starts capture, completes segments, and saves the result. System callbacks can arrive late, so it checks session and segment IDs first. When changing pause, stop, or discard, verify the state and files along that path.
- **Display capture excludes Kap2 by application.** [RegionPicker](../src-tauri/native/Recording/RegionPicker.swift) retains a transparent, click-through selection window for full-screen capture so ScreenCaptureKit can list Kap2 even when its other windows are closed.
- **Recovery resumes from the journal.** [RecordingRecovery](../src-tauri/native/Recording/RecordingRecovery.swift) records the publication attempt and file identity before publishing the output exclusively. It removes processed segments only after recording completion. If the process exits in between, the next launch can verify publication by file identity. Preserve the ability to read and recover old data when changing journal or history formats.
- **The editor timeline keeps trim, viewport, and decoding separate.** [TimelineEditing](../src-tauri/native/Editing/TimelineEditing.swift) defines source-time bounds and the viewport projection. [EditorTimeline](../src-tauri/native/Editing/EditorTimeline.swift) renders the ruler, playhead, and trim, then commits a range only after a successful gesture. [TimelineFrames](../src-tauri/native/Editing/TimelineFrames.swift) uses nearby cached thumbnails from the current source while visible samples decode. It clears those thumbnails when the source changes and ignores late callbacks from earlier sources. Player callbacks advance the playhead in [Editor](../src-tauri/native/Editing/Editor.swift), which persists existing edit settings and builds the export range from the committed endpoints. Zoom and temporary pointer previews live in the editor session.
- **A trim-handle preview follows the boundary.** The editor queues one player seek at a time and reads the latest handle position after each seek. Releasing the handle shows the frame at the committed playhead and leaves playback paused. The timeline owns the playhead and moves it to the new in point when the committed range excludes it.
- **Editor and conversion windows have independent lifetimes.** [EditorWindows](../src-tauri/native/Editing/EditorWindows.swift) keeps one editor per recording ID so the file has one owner for its saved edits. [ExportResultWindow](../src-tauri/native/Export/ExportResultWindow.swift) keeps one result window per conversion. The source editor can close or reopen while a conversion or its result stays available.
- **Preview surfaces inherit the window's appearance.** The editor, conversion result, and history leave their preview areas transparent so the system window background remains visible around the media. [PreviewMediaFrame](../src-tauri/native/Editing/VideoPreview.swift) outlines the fitted image in conversion results and history with a one-pixel stroke that follows the window's appearance and backing scale. [RecordingLibrary](../src-tauri/native/History/RecordingLibrary.swift) preserves legacy preset IDs across catalog writes.
- **History windows show before checking the catalog.** [RecordingLibrary](../src-tauri/native/History/RecordingLibrary.swift) and [ExportHistory](../src-tauri/native/History/ExportHistory.swift) validate file paths on background snapshots. Both windows reuse visible [history rows](../src-tauri/native/History/HistoryNavigation.swift) and keep selection by entry ID. [LibraryWindow](../src-tauri/native/History/LibraryWindow.swift) pairs a vertical list of 16:9 thumbnails with the paused player and file details on one continuous window surface. The window loads posters for visible rows on demand and discards outdated requests.
- **AppKit owns the macOS 26 sidebar and window chrome.** Recording History and [Preferences](../src-tauri/native/Preferences/PreferencesSidebar.swift) float full-height system sidebar items over the standard opaque window background. AppKit draws the window outline and sidebar's active shadow, extends the detail pane under the sidebar, and supplies the safe area for the media card and existing Tauri content view. Preferences uses the system `Canvas` color and sends the selected section through the desktop bridge. Earlier macOS versions keep the existing sidebar layouts.
- **Keyboard commands belong to the window that can act on them.** [DesktopShortcuts](../src-tauri/native/Desktop/DesktopShortcuts.swift) defines local chords and the Preferences reference. Recording History binds Space to its preview through the window so it works with thumbnail focus and with the sidebar collapsed. [RecordingHotKey](../src-tauri/native/Recording/RecordingHotKey.swift) registers the optional cross-app recording commands. [DockQuit](../src-tauri/native/Desktop/DockQuit.swift) maps ordinary Dock-originated quit events to the active window’s close action and forwards other quit events to AppKit.
- **Open desktop windows are available from the Dock.** [WindowPresentation](../src-tauri/native/Desktop/WindowPresentation.swift) enables Dock mode when showing an editor, history, recovery, or Preferences window. Closing the last visible or minimized desktop window returns Kap2 to menu-bar mode.
- **Native pointer feedback follows hit testing.** [ActionControls](../src-tauri/native/Desktop/ActionControls.swift) bounds cursor regions to the visible part of each control's hit area. The editor timeline and recording selection use their gesture hit tests to choose a cursor.
- **File publication and job state have separate owners.** [VideoExport](../src-tauri/native/Export/VideoExport.swift) stages the file on the destination volume and publishes it atomically. Desktop quick save reserves a numbered name at publication. Explicit Save As can replace the chosen destination. Agent exports fail if the destination exists. [ExportService](../src-tauri/native/Export/ExportService.swift) uses the published path for the result and history. A disk export completes at publication. A share is cancellable through delivery. Export History receives progress from both routes. Agent status continues to use the existing state, path, and error fields, and Agent cancellation applies to Agent jobs.
- **Short GIF sizes come from a completed encode.** The editor debounces a background trial for the selected GIF range of up to three seconds. It displays the byte count after the shared encoder finishes within the trial budget. A range, format, or encoding option change discards the old result. An unchanged source and request can reuse the trial file through the same staging and publication path as a regular export. The conversion result reads size from the published file.
- **The desktop service enforces access and compatibility.** The CLI and MCP share desktop logic. Socket access is limited to the same macOS user, and [AgentControl](../src-tauri/native/Agent/AgentControl.swift) checks request authorization. Keep command names, JSON fields, and error codes stable, and verify the packaged contract using the current build.

When changing these boundaries, record the reason and compatibility impact here. Track progress and verification results in the corresponding PR or issue.

## User settings

Kap2 stores preferences at `~/Library/Application Support/Kap2/settings.json`. Each macOS user shares this file across Kap2 installations. It holds language, appearance, shortcuts, capture and playback options, device choices, and export defaults. The desktop owns the writes through [SettingsStore](../src-tauri/native/Preferences/SettingsStore.swift).

The first desktop launch imports legacy values from UserDefaults. Later launches read the file and run each required migration in order. Writes use a private temporary file and atomic replacement under a file lock. If a version is unsupported or a document cannot be read, Preferences reports the problem and keeps the file available for recovery. Restart Kap2 after editing the file externally.

For a schema change, increment `schemaVersion`, check in the new JSON Schema, and add a migration that reads the previous shape and emits exactly the next version. Test the upgrade with a fixture from that version. The [version 2 schema](settings-v2.schema.json) adds an optional global pause shortcut. The [version 1 schema](settings-v1.schema.json) is kept for reference.

macOS manages screen recording permission and login item approval. Kap2's local Agent Access is a device authorization set through its menu. Plugin preferences belong to their [plugin configuration](desktop.md#plugins).

## Build and verification

Run these commands from the repository root. The last command uses the app built in this checkout.

~~~sh
npm ci
npm run check
npm run verify:native
bash scripts/package-macos.sh local
npm run check:agent -- src-tauri/target/release/bundle/macos/kap2.app/Contents/MacOS/kap2 --offline
~~~

`verify:native` and [macOS CI](../.github/workflows/macos.yml) share the same [script](../scripts/verify-native.py). It generates synthetic media in a temporary directory and covers recording state, Agent Access, recovery, segment joining, history, trim, and export publication and cancellation. Use `npm run verify:native -- --swift-filter ExportServiceTests` to rerun the shared export tests with the same generated media. On Apple Silicon with Command Line Tools 26.2, the script adds the Swift Testing framework and macro paths automatically.

On a Mac with a logged-in desktop session, run `npm run verify:native -- --desktop-windows` to use an isolated test bundle. It checks reopening in the background and foreground, dismissing selection or permission guidance when opening a video, reusing the same editor when its video is opened again, restoring the original window after minimizing it, retaining the selected mode after switching to full-screen capture, and keeping independent editor and export result windows. Reopen tests use the native entry point and Launch Services, with synthetic video and a separate history directory.

`check:agent --offline` checks CLI help, the JSON contract, and MCP handshakes. `bash scripts/verify-dmg-install.sh` copies the app from a DMG and launches it. CI also generates media with `verify:native -- --fixture-out <file>` for `verify-dmg-install.sh agent <file>`. That check verifies default denial, authorization, and revocation in a dedicated account. Verify system recording authorization, live window capture, and device input on the target Mac with a test window and devices.

[src/locales](../src/locales) supplies language resources for the WebView and native app. After editing both catalogs, run `npm run check` to check keys and placeholders. When native resources change, run `python3 scripts/verify-localizations.py <app.bundle>` to verify the packaged result.

## Local installation and distribution

- `bash scripts/install-local.sh` builds, installs, and launches Kap2. Use `--reuse` to install the last build from this checkout. Ad hoc builds use a code hash as their signing identity, so a changed build requires a new screen recording grant. Set `APPLE_SIGNING_IDENTITY` to the same keychain signing identity on every local build. After the initial grant for that identity, compatible signed updates can reuse it. Verify two builds on the target Mac before relying on a new signing setup.
- For a dedicated local certificate, place its SHA-1 fingerprint in `~/Library/Application Support/Kap2/local-signing-fingerprint`. Local packaging uses that keychain identity without a timestamp. The installer verifies the bundled signature against the configured certificate before replacing the installed app. An explicit `APPLE_SIGNING_IDENTITY` selects the standard signing path.
- `bash scripts/package-macos.sh unsigned` builds and verifies the Apple Silicon app and DMG with an ad hoc signature. `preview` remains an alias. Find the DMG in `src-tauri/target/release/bundle/dmg`.
- A push to `main` runs the [macOS workflow](../.github/workflows/macos.yml). The `plan` job derives the next version from Conventional Commits since the latest `vX.Y.Z` tag and runs `scripts/version.mjs`; the `validate` job applies that version, runs all checks, builds the unsigned DMG, and verifies installation, launch, and Agent Access; the `release` job uses the `bubkoo/bot` GitHub App token to commit the version files, push the commit and `vX.Y.Z` tag atomically, and publish the verified DMG as the latest GitHub release. A release commit carries `[skip ci]`, so it does not start another run.
- Configure the `bubkoo/bot` GitHub App secrets `APP_ID` and `PRIVATE_KEY` in this repository. The app needs `contents: write` on `bubkoo/kap2`. The plan job stops before the macOS build when these secrets are missing.
- Commits that do not follow Conventional Commits do not trigger a release. Use `feat:` for a minor bump, `fix:`, `perf:`, `refactor:`, or `revert:` for a patch bump, and `!` or `BREAKING CHANGE:` for a breaking change (a minor bump while the major version is 0). The first releasable commit on `main` without a stable tag publishes the current app version as the baseline release. Use `workflow_dispatch` with `release_as` to force a version.
- Releases use an ad hoc signature and are not notarized, so macOS may block first launch until the user allows it in System Settings. Each ad hoc build has a different code hash, so users must grant Screen Recording access again after updating. Keep every version location in sync through `node scripts/version.mjs set <version>`; it updates the Tauri config, package manifests and locks, and the MCP and plugin version fallbacks, and `npm run check` verifies they match.
