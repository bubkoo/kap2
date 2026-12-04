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
    Agent --> ExportJobs["AgentExports"]
    ExportJobs --> VideoExport["VideoExport"]
    Desktop --> Editor["Editor"]
    Editor --> Timeline["Editor timeline"]
    Timeline --> Frames["Visible thumbnail cache"]
    Editor --> VideoExport
    Editor --> History["ExportHistory"]
    ExportJobs --> History
~~~

## Entry points and responsibilities

| Location | Responsibility |
| --- | --- |
| [src-tauri/src/lib.rs](../src-tauri/src/lib.rs) | With arguments, the executable enters the Swift CLI before initializing the desktop or single-instance handling. With no arguments, it starts the desktop app. |
| [src-tauri/control](../src-tauri/control) | The CLI handles arguments and waiting. MCP handles stdio and tool calls. `ControlCommands.swift` defines command help, offline discovery, and MCP inputs. `ControlProtocol.swift` defines IPC messages. |
| [ControlServer.swift](../src-tauri/native/ControlServer.swift) and [AgentControl.swift](../src-tauri/native/AgentControl.swift) | The server handles socket I/O and checks that the client runs under the same account. The desktop main thread checks Agent Access, screen recording permission, and job state before calling the recording or export service. |
| [RecordingService.swift](../src-tauri/native/RecordingService.swift) | Manages the recording lifecycle, segments, and automatic stopping. The desktop and Agent share recovery records and recording history. |
| [VideoExport.swift](../src-tauri/native/VideoExport.swift) and [AgentExports.swift](../src-tauri/native/AgentExports.swift) | Share encoding and file publication. Agent exports track request IDs, trim ranges, and job state, then add finished exports to history. |

[build.rs](../src-tauri/build.rs) links Swift into the main executable. The app build and [SwiftPM native tests](../src-tauri/Package.swift) both collect Swift files from `src-tauri/native/`. The desktop library and control client share `ControlProtocol.swift` and `ControlSocket.swift`. [SwiftPM](../src-tauri/control/Package.swift) and its lockfile manage the MCP SDK dependency.

## Design constraints

- **One service advances the recording.** [RecordingService](../src-tauri/native/RecordingService.swift) owns the session, starts capture, completes segments, and saves the result. System callbacks can arrive late, so it checks session and segment IDs first. When changing pause, stop, or discard, verify the state and files along that path.
- **Recovery resumes from the journal.** [RecordingRecovery](../src-tauri/native/RecordingRecovery.swift) records the publication attempt and file identity before publishing the output exclusively. It removes processed segments only after recording completion. If the process exits in between, the next launch can verify publication by file identity. Preserve the ability to read and recover old data when changing journal or history formats.
- **The editor timeline keeps trim, viewport, and decoding separate.** [TimelineEditing](../src-tauri/native/TimelineEditing.swift) defines source-time bounds and the viewport projection. [EditorTimeline](../src-tauri/native/EditorTimeline.swift) renders the ruler, playhead, and trim, then commits a range only after a successful gesture. [TimelineFrames](../src-tauri/native/TimelineFrames.swift) uses nearby cached thumbnails from the current source while visible samples decode. It clears those thumbnails when the source changes and ignores late callbacks from earlier sources. Player callbacks advance the playhead in [Editor](../src-tauri/native/Editor.swift), which persists existing edit settings and builds the export range from the committed endpoints. Zoom and temporary pointer previews live in the editor session.
- **Editor and conversion windows have independent lifetimes.** [Recorder](../src-tauri/native/Recorder.swift) keeps one editor per recording ID so the file has one owner for its saved edits. [ExportResultWindow](../src-tauri/native/ExportResultWindow.swift) keeps one result window per conversion. The source editor can close or reopen while a conversion or its result stays available.
- **History windows show before checking the catalog.** [RecordingLibrary](../src-tauri/native/RecordingLibrary.swift) and [ExportHistory](../src-tauri/native/ExportHistory.swift) validate file paths on background snapshots. [HistoryTable](../src-tauri/native/HistoryNavigation.swift) reuses visible row views and keeps selection by entry ID. [LibraryWindow](../src-tauri/native/LibraryWindow.swift) requests recording thumbnails for the viewport and discards outdated requests when it changes.
- **Keyboard commands belong to the window that can act on them.** [DesktopShortcuts](../src-tauri/native/DesktopShortcuts.swift) defines local chords and the Preferences reference. [RecordingHotKey](../src-tauri/native/RecordingHotKey.swift) registers the optional cross-app recording commands. [DockQuit](../src-tauri/native/DockQuit.swift) maps ordinary Dock-originated quit events to the active window’s close action and forwards other quit events to AppKit.
- **Native pointer feedback follows hit testing.** [ActionControls](../src-tauri/native/ActionControls.swift) bounds cursor regions to the visible part of each control's hit area. The editor timeline and recording selection use their gesture hit tests to choose a cursor. Floating controls track the pointer when their windows are non-key.
- **File publication and job state have separate owners.** [VideoExport](../src-tauri/native/VideoExport.swift) stages the file on the destination volume and publishes it atomically. Desktop quick save reserves a numbered name at publication and reports the resulting path to the window and history. The editor and Agent export service update job state and history. Changes to cancellation should cover cancellation before publication, the state after publication, and existing destination files.
- **The desktop service enforces access and compatibility.** The CLI and MCP share desktop logic. Socket access is limited to the same macOS user, and [AgentControl](../src-tauri/native/AgentControl.swift) checks request authorization. Keep command names, JSON fields, and error codes stable, and verify the packaged contract using the current build.

When changing these boundaries, record the reason and compatibility impact here. Track progress and verification results in the corresponding PR or issue.

## User settings

Kap2 stores preferences at `~/Library/Application Support/Kap2/settings.json`. Each macOS user shares this file across Kap2 installations. It holds language, appearance, shortcuts, capture and playback options, device choices, and export defaults. The desktop owns the writes through [SettingsStore](../src-tauri/native/SettingsStore.swift).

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

`verify:native` and [macOS CI](../.github/workflows/macos.yml) share the same [script](../scripts/verify-native.py). It generates synthetic media in a temporary directory and covers recording state, Agent Access, recovery, segment joining, history, trim, and export cancellation. On Apple Silicon with Command Line Tools 26.2, the script adds the Swift Testing framework and macro paths automatically.

On a Mac with a logged-in desktop session, run `npm run verify:native -- --desktop-windows` to use an isolated test bundle. It checks reopening in the background and foreground, dismissing selection or permission guidance when opening a video, restoring the original editor window after minimizing it, and retaining the selected mode after switching to full-screen capture. Reopen tests use the native entry point and Launch Services, with synthetic video and a separate history directory.

`check:agent --offline` checks CLI help, the JSON contract, and MCP handshakes. `bash scripts/verify-dmg-install.sh` copies the app from a DMG and launches it. CI also generates media with `verify:native -- --fixture-out <file>` for `verify-dmg-install.sh agent <file>`. That check verifies default denial, authorization, and revocation in a dedicated account. Verify system recording authorization, live window capture, and device input on the target Mac with a test window and devices.

[src/locales](../src/locales) supplies language resources for the WebView and native app. After editing both catalogs, run `npm run check` to check keys and placeholders. When native resources change, run `python3 scripts/verify-localizations.py <app.bundle>` to verify the packaged result.

## Local installation and distribution

- `bash scripts/install-local.sh` builds, installs, and launches Kap2. Use `--reuse` to install the last build from this checkout. Ad hoc builds use a code hash as their signing identity, so a changed build requires a new screen recording grant. Set `APPLE_SIGNING_IDENTITY` to the same keychain signing identity on every local build. After the initial grant for that identity, compatible signed updates can reuse it. Verify two builds on the target Mac before relying on a new signing setup.
- For a dedicated local certificate, place its SHA-1 fingerprint in `~/Library/Application Support/Kap2/local-signing-fingerprint`. Local packaging uses that keychain identity without a timestamp. The installer verifies the bundled signature against the configured certificate before replacing the installed app. An explicit `APPLE_SIGNING_IDENTITY` selects the standard signing path.
- `bash scripts/package-macos.sh preview` builds and verifies the Apple Silicon app and DMG. Find the DMG in `src-tauri/target/release/bundle/dmg`.
- To publish a private preview, run the [macOS workflow](../.github/workflows/macos.yml) on `main`, enable **Publish the validated DMG as a private prerelease**, and enter the version from the app configuration. The workflow publishes the DMG that passed installation, launch, and Agent Access checks. Preview tags use `v<version>-preview.<run-id>`. Previews use ad hoc signing, and macOS may ask for confirmation on first launch.
- For a signed release, configure `APPLE_SIGNING_IDENTITY`, `APPLE_CERTIFICATE` (base64-encoded P12), `APPLE_CERTIFICATE_PASSWORD`, `APPLE_API_KEY`, `APPLE_API_ISSUER`, and `APPLE_API_KEY_P8` in GitHub Secrets. A tag matching the [app version](../src-tauri/tauri.conf.json) triggers signing, notarization, DMG verification, and publication in the private repository. Verify a clean install and an upgrade on an Apple Silicon Mac before distribution.
