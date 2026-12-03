# Kap2

Kap2 is a macOS menu bar recorder for regions, windows, displays, cameras, and USB devices. Trim a recording, adjust its dimensions and frame rate, and export it as a video or animation. Agents can list windows, record, and export through the same `kap2` executable.

Start with [AGENTS.md](AGENTS.md) for code entry points, contribution guidelines, and verification commands. The [architecture guide](docs/architecture.md) explains why the code is organized this way.

## Install and record

Kap2 requires Apple Silicon and macOS 15 or later. Repository members can download the `Kap2-macOS-arm64-preview` artifact from [macOS CI](https://github.com/bubkoo/kap2/actions/workflows/macos.yml), open the DMG, and drag Kap2 into Applications. To install from source, run `bash scripts/install-local.sh`.

1. Click Kap2 in the menu bar or press `⌥⇧R`. Grant screen recording access when prompted.
2. Select a region, window, or display and click the red **Record** button. Desktop recording defaults to a three-second countdown.
3. Click the menu bar icon to stop. Kap2 saves the original to `~/Movies/Kap2` and opens the editor.

Choose System Default, English, or Simplified Chinese in Preferences, then relaunch Kap2 to apply the change. The [desktop guide](docs/desktop.md) covers camera and USB recording, audio, export, plugins, and recovery.

AV1, WebM, and APNG exports require a separate FFmpeg installation. See the [export guide](docs/desktop.md#edit-and-export) for installation instructions and encoder requirements.

## Use Kap2 through CLI or MCP

Enable **Allow Local Agent Access** in the Kap2 menu and grant Kap2 screen recording access in System Settings. Run the client under the same macOS account as Kap2. This example assumes Kap2 is installed at `/Applications/Kap2.app`.

~~~sh
kap2=/Applications/Kap2.app/Contents/MacOS/kap2
"$kap2" schema --json
"$kap2" targets --json
~~~

Register Kap2 with Codex, then open a new session to discover its tools.

~~~sh
codex mcp add kap2 -- "$kap2" --mcp
~~~

The [Agent Control Guide](docs/agent-control.md) covers window recording, time-range exports, status queries, retries, and configuration for other MCP clients.

## Develop and verify

Install Node.js 22, Rust, and Swift 6. Builds use the macOS 26.2 SDK, and CI pins Node.js 22.17, Rust 1.93, and Xcode 26.2. Media regressions also need Python 3, `ffmpeg`, and `ffprobe`.

~~~sh
npm ci
npm run check
npm run tauri dev
~~~

| Task | Command |
| --- | --- |
| Check TypeScript and translations | `npm run check` |
| Test recording, recovery, history, authorization, and export | `npm run verify:native` |
| Build and verify a local App bundle | `bash scripts/package-macos.sh local` |
| Check packaged CLI contracts and MCP handshakes | `npm run check:agent -- src-tauri/target/release/bundle/macos/kap2.app/Contents/MacOS/kap2 --offline` |
| Install and start a local build | `bash scripts/install-local.sh` |

`verify:native` runs the same tests as macOS CI and generates its media fixtures. See [Build and verification](docs/architecture.md#build-and-verification) for installer checks, system permissions, and live recording tests.
