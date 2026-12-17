<p align="center">
  <img src="src-tauri/icons/icon.png" width="88" alt="Kap2 app icon">
</p>

<h1 align="center">Kap2</h1>

<p align="center">A macOS menu bar screen recorder with a built-in editor.</p>

<p align="center">
  <a href="https://github.com/bubkoo/kap2/releases">Download</a> ·
  <a href="#install-and-record">Quick Start</a> ·
  <a href="#use-kap2-through-cli-or-mcp">CLI &amp; MCP</a>
</p>

<p align="center">Apple Silicon · macOS 15+</p>

| Light | Dark |
| :---: | :---: |
| <img src="docs/assets/kap2-editor.png" width="400" alt="Kap2 editor in light mode"> | <img src="docs/assets/kap2-editor-dark.png" width="400" alt="Kap2 editor in dark mode"> |

## Install and record

Download the Apple Silicon DMG from [GitHub Releases](https://github.com/bubkoo/kap2/releases), open it, and drag Kap2 into Applications. Releases use an ad hoc signature and may be blocked by macOS on first launch. Because the signature changes between builds, macOS asks for Screen Recording access again after an update.

1. Click Kap2 in the menu bar or press `⌥⇧R` to open the recording toolbar. Grant screen recording access when prompted.
2. Select a region, window, or display and click **Record**. Desktop recording starts after a three-second countdown by default.
3. Click the menu bar icon to stop. Kap2 saves the original to `~/Movies/Kap2` and opens the editor. Drag the trim handles, choose an output format, and click **Convert**.

## Record, edit, and export

Kap2 also records cameras and USB devices. Open an existing video to trim it, then adjust the output size and frame rate before exporting as MP4, GIF, WebM, or APNG.

AV1, WebM, and APNG exports require a separate FFmpeg installation. See the [export guide](docs/desktop.md#edit-and-export) for setup and encoder requirements.

Choose System Default, English, or Simplified Chinese in Preferences, then relaunch Kap2 to apply the change. The [desktop guide](docs/desktop.md) also covers audio, recording history, plugins, and recovery.

## Use Kap2 through CLI or MCP

The bundled CLI and MCP can list windows, record a window, and export a time range. Enable **Allow Local Agent Access** in the Kap2 menu and grant screen recording access in System Settings. Run the client under the same macOS account as Kap2.

~~~sh
kap2=/Applications/Kap2.app/Contents/MacOS/kap2
"$kap2" schema --json
"$kap2" targets --json
~~~

Register Kap2 with Codex, then open a new session to discover its tools.

~~~sh
codex mcp add kap2 -- "$kap2" --mcp
~~~

The [Agent Control Guide](docs/agent-control.md) covers recording, exports, status queries, retries, and configuration for other MCP clients.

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

`verify:native` runs the same tests as [macOS CI](https://github.com/bubkoo/kap2/actions/workflows/macos.yml) and generates its media fixtures. See [AGENTS.md](AGENTS.md) for code entry points and contribution guidelines, and the [architecture guide](docs/architecture.md#build-and-verification) for build and verification details.
