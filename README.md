# Kap2

A macOS menu bar screen recorder built with Tauri 2 and Swift ScreenCaptureKit. The English interface supports System, Light and Dark appearances.

## Record

1. Click the Kap2 menu bar icon or press `⌥⇧R` to open the recording toolbar. Grant screen recording access when prompted.
2. Area mode restores the most recent available recording area or starts with a centered selection. Drag inside the area to move it, or drag any of its eight handles to resize it, including across the opposite edge. The crop button opens size and position fields, recent areas, and aspect ratio presets. **Guides** offers **3 × 3 Grid**, **Crosshair**, and **None**. Hold Shift to constrain proportions or Option to resize from the center. Use the window button to choose a window from its preview or the full screen button to select a display. Kap2 brings the selected window forward. If macOS requests Accessibility access, grant it in System Settings and return to Kap2 to bring the selected window forward.
3. Click the red **Record** button or press Return to start. Press Esc to cancel the current step. It closes the window picker, discards an unfinished size or position edit, reverts an active area drag, or collapses **Area Options**. Press Esc from the recording toolbar to close the selection.
4. During recording the Kap2 menu bar icon has a pulsing red center, or a steady dot when Reduce Motion is on. Click it to stop or Option-click to pause. When paused, click it to resume. The right-click menu shows elapsed time and recording controls. The global shortcut stops an active or paused recording. macOS also displays a system stop control during screen recording.
5. The icon shows a saving state. The recording is saved in `~/Movies/Kap2` and opens in the editor.

Choose **Camera Only…** from the recording menu to record a camera. Select a camera and a microphone, or choose **None** for the microphone. The same menu bar controls pause, resume and stop the recording.

Choose **USB Device…** to record an iPhone or iPad screen. Connect and unlock the device with a USB data cable, then trust the Mac if prompted. Select the device and click **Record**. If the device disconnects during recording, completed segments are available in **Recording Recovery**.

Choose **Discard Recording…** from the recording menu to end an active or paused recording and move its segments to the Trash after confirmation. Use `⌘D` while Kap2 is the active app.

Open **Preferences…** from the right-click menu or the toolbar’s **More Options** button. Set cursor visibility, click highlights and the 30 or 60 FPS screen capture rate in **Recording**. Enable **System Audio** and **Microphone** independently, or choose a microphone from the menu or Preferences. The default input is used if the preferred device is disconnected. If microphone access is denied, open System Settings or choose **Continue Without Microphone**.

**General** includes appearance, the global recording shortcut and **Start Automatically**. The shortcut can be disabled or replaced.

## Command-line and agent control

Turn on **Allow Local Agent Access** in the Kap2 menu and grant Kap2 screen recording access in macOS. The main executable also accepts scripts from the same macOS account. Run it without arguments to open Kap2. Script requests start the desktop app when needed.

```sh
kap2=/Applications/Kap2.app/Contents/MacOS/kap2
"$kap2" targets --json
"$kap2" record --target "$target_id" --duration 15s --json
"$kap2" export --asset "$asset_id" --format gif --start-ms 1000 --end-ms 4000 --json
```

Use the `target_id` from the window list and the `asset_id` from the saved recording. Window targets stay valid for two minutes while the window remains available. Agent recordings capture window video for 1 to 60 seconds and appear in Recording History. Exported MP4 and GIF files go to `~/Movies/Kap2/Exports` using unique names.

Use `--no-wait` to return a recording or export ID immediately. Check its state with `recording` or `export-status`. Use `stop` to save an agent recording early and `cancel-export` to cancel an ongoing export. Use the same `--request-id` and arguments to retry a request and retrieve its existing task.

Use the same executable with `--mcp` to serve MCP over stdio.

```json
{
  "mcpServers": {
    "kap2": {
      "command": "/Applications/Kap2.app/Contents/MacOS/kap2",
      "args": ["--mcp"]
    }
  }
}
```

Update existing scripts and MCP configurations to use the main executable path above. In MCP configurations, replace the old `mcp` argument with `--mcp`. MCP tools list windows, start and stop recordings, and export assets to MP4 or GIF. Use the returned IDs to query or cancel jobs.

## Edit and export

Playback loops over the selected time range while the editor is in focus. Press Space to play or pause, hover the timeline to preview a frame, and use the two handles to trim time. The editor previews and exports the whole frame at the selected output size. Use the speaker control to mute preview and export audio.

Set the output size using either linked pixel field or a percentage preset, then set the frame rate. Choose MP4 (H.264, H.265 or AV1), WebM, GIF or APNG. GIF shows an estimated file size, and **Loop** controls playback repetition for GIF and APNG. Choose **Save to Disk**, **Copy to Clipboard**, **Open With…**, or an installed share plugin, then click **Convert**. The result offers actions to copy, open and reveal the file. **Back to Editing** or Esc returns to the original recording with the same settings. Press Esc during an export to cancel it.

Use the **Export** preferences to set the default save folder, animation looping and lossy GIF compression. The **Export History** window lists conversion outcomes and provides actions for the exported file or the original recording.

AV1, WebM and APNG use FFmpeg with SVT-AV1, VP9 and APNG encoders. Kap2 checks the bundled tools directory, PATH and the usual Homebrew locations.

Open **Recording History** from the menu bar or Preferences to browse thumbnails, durations and dates. Click **Edit** to reopen a recording. Time trim, mute and export settings are saved separately for each video and restored after restarting Kap2. Existing MP4 recordings in `~/Movies/Kap2` are discovered automatically.

Choose **Open Video…** from the menu bar, or drop an MP4, MOV or M4V from Finder onto the menu bar icon, Preferences, history window or editor. Imported videos stay in their original location. Kap2 stores file bookmarks to follow moves when macOS can resolve them, and reports unavailable or unreadable files without discarding saved edits.

History and editing settings are stored in `~/Library/Application Support/Kap2/history.json`. A detected source-file replacement resets its previous editing settings. An unreadable settings file is preserved and reported instead of silently overwritten.

## Plugins

Open **Preferences → Plugins** directly, or choose **Manage Plugins…** from the menu bar or the editor’s **+** menu. **Discover** lists Kap plugins from npm, and **Installed** shows the packages on this Mac. Each row shows its version and description, with a switch for installation and a configuration button when settings are available. Plugin settings open within the tab and use each plugin’s schema, with a JSON editor for advanced settings. You can also import a prepared package folder or install by package name.

Plugins run with Node.js 20 or newer, and registry installation also requires npm. The editor exposes edit services through **+** and share services through the destination picker. Toggle installed recording services from the plugin row or **More Options**.

Kap2 implements the [Kap service interface](https://github.com/wulkano/kap/blob/c42692fa63ac71ed192e01684beb78a1b864aa88/docs/plugins.md), including the recording lifecycle and persisted cleanup state. Plugins that rely on Electron windows, private Aperture APIs or hardcoded OAuth callbacks may require changes. Kap2 receives plugin callbacks at `kap2://plugins/<package>/<callback>`.

## Recover an interrupted recording

Open **Recording Recovery** from Preferences or the menu bar. Kap2 also opens it on launch when an interrupted recording or failed save needs attention. Click **Recover** to join readable completed segments, **Retry Save** after a failure, or **Save As…** to choose another MP4 location. Successful recovery opens the editor and adds the result to history.

Session journals and segments are stored in `~/Movies/Kap2/.recovery`. During screen capture, the writer periodically commits playable fragments. After an interruption, **Recover** can use those fragments together with complete segments. The remaining tail can be lost. Kap2 keeps the original partial file and reports damaged or unavailable segments. It cleans up finished inputs after the resulting video has been published and its completion recorded. Existing destination files are preserved.

Kap2 opens Recording Recovery when starting, pausing or stopping takes longer than 15 seconds. It keeps waiting for the capture and writer to finish. Saving shows a delay message after 30 seconds without progress. **Cancel Save** allows another attempt once the save task settles. **Quit and Recover Later** keeps completed segments for the next launch.

## Develop

Requires Apple Silicon, macOS 15 or newer, Node.js, Rust, and a Swift 6 toolchain with the macOS 26.2 SDK. CI uses Xcode 26.2 and tests the resulting build on macOS 15.

```sh
npm ci
npm run tauri dev
npm run tauri build -- --bundles app
```

Swift capture and editing code runs inside the app process. Grant screen recording permission to the packaged Kap2 app. For temporary local signing:

```sh
APPLE_SIGNING_IDENTITY=- npm run tauri build -- --bundles app --debug
```

Install a local build in `/Applications/Kap2.app` with `bash scripts/install-local.sh`. This builds the signed app bundle, stages it, waits for Kap2 to quit, then replaces and opens it. Run `bash scripts/install-local.sh --reuse` to install the most recent release bundle from this checkout. If the installed bundle already matches, the script exits immediately.

The installer uses ad hoc signing by default. Set `APPLE_SIGNING_IDENTITY` to a valid signing identity in your Keychain to use it for local builds. macOS may request Screen Recording permission again after a signing requirement change.

## Language

Kap2 supports English and Simplified Chinese. It follows your Mac's preferred languages by default. To use a different language for Kap2, select it in System Settings under General → Language & Region → Applications, then reopen Kap2.

Translations live in the shared JSON catalogs under `src/locales`. The build prepares macOS language resources from the same catalogs. Run `npm run check:localization` to verify translation keys and placeholders.

## Validation

The macOS workflow builds an Apple Silicon installer and runs the media and history regressions on macOS 15. To build and verify a local preview installer, run `npm ci` and `bash scripts/package-macos.sh preview`. The DMG is in `src-tauri/target/release/bundle/dmg`.

For distribution, configure the Developer ID application certificate in GitHub Secrets as `APPLE_SIGNING_IDENTITY`, `APPLE_CERTIFICATE` (base64-encoded P12), and `APPLE_CERTIFICATE_PASSWORD`. Set `APPLE_API_KEY` to the App Store Connect key ID, `APPLE_API_ISSUER` to the issuer ID, and `APPLE_API_KEY_P8` to the private key contents. Push a version tag matching the app version to run signature and notarization checks and publish the DMG in the private repository. Verify a fresh install and an upgrade on an Apple Silicon Mac before sharing the installer.

The regressions below require macOS and the Swift toolchain; media checks also require ffmpeg and ffprobe. Recovery tests kill a fixture process, restore completed segments, check exclusive publication and retry, and cover canceled/delayed saves, late completion, damaged/missing/unfinished segments and corrupt logs. They verify decoded video, duration, audio markers and timestamp order.

```sh
python3 scripts/verify-recording-recovery.py
python3 scripts/verify-recording-join.py
```

The history store regression covers per-video restoration, file identity, moved/replaced/missing files and corrupt-state preservation:

```sh
test_dir=$(mktemp -d)
node scripts/localizations.mjs --output "$test_dir"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx15.0 \
  src-tauri/native/{Localization,RecordingLibrary}.swift scripts/verify-history.swift \
  -o "$test_dir/verify-history"
"$test_dir/verify-history"
```


The recording-state and export regressions share a generated audio and video fixture. Run these commands with full Xcode selected.

~~~sh
test_dir=$(mktemp -d)
ffmpeg -v error -nostdin -f lavfi -i 'testsrc2=s=960x540:r=30' \
  -f lavfi -i 'sine=frequency=440:sample_rate=48000' \
  -t 8 -c:v libx264 -preset ultrafast -c:a aac "$test_dir/fixture.mp4"
KAP2_TEST_MEDIA="$test_dir/fixture.mp4" xcrun swift test --package-path src-tauri --disable-xctest
xcrun swiftc -swift-version 6 -target arm64-apple-macosx15.0 \
  src-tauri/native/{Localization,VideoExport,VideoPreview,ExternalTool}.swift scripts/verify-export.swift \
  -o "$test_dir/verify-export"
"$test_dir/verify-export" "$test_dir"
python3 scripts/verify-export-output.py "$test_dir/cropped.mp4"
~~~

After building the preview DMG, run `bash scripts/verify-dmg-install.sh` with Kap2 closed. The script copies the app from the DMG, detaches the image and launches the installed copy. On a dedicated macOS account with no existing Agent Access preference, pass `agent "$test_dir/fixture.mp4"` to also verify default denial, authorization and revocation through the bundled CLI and MCP server.

### Private preview releases

Open the **macOS** workflow in GitHub Actions and select **Run workflow**. Enable **Publish the validated DMG as a private prerelease** and enter the version from `src-tauri/tauri.conf.json`. Select `main` for routine distribution. A dispatch on a feature branch can exercise the same pipeline before merge.

The workflow publishes the DMG that passed install, launch, and CLI/MCP Agent Access checks. Tags use `v<version>-preview.<run-id>`, so previews do not consume the stable version tag. The workflow only publishes while the repository is private. Previews use an ad hoc signature and may encounter Gatekeeper on first launch after download.
