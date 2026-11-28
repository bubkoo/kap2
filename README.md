# Kap2

A macOS menu bar screen recorder built with Tauri 2 and Swift ScreenCaptureKit. The English interface supports System, Light and Dark appearances.

## Record

1. Click the Kap2 menu bar icon or press `⌥⇧R` to open the recording toolbar. Grant screen recording access when prompted.
2. Area mode restores the most recent available recording area or starts with a centered selection. Drag inside the area to move it, or drag any of its eight handles to resize it, including across the opposite edge. The crop button opens size and position fields, recent areas, and aspect ratio presets. **Guides** offers **3 × 3 Grid**, **Crosshair**, and **None**. Hold Shift to constrain proportions or Option to resize from the center. Use the window button to choose a window from its preview or the full screen button to select a display. Kap2 brings the selected window forward. If the toolbar shows **Bring Window Forward**, use it to grant Accessibility access and retry.
3. Click the red **Record** button or press Return to start. Press Esc to cancel the selection.
4. Click the menu bar icon to stop, or Option-click it to pause. When paused, click it to resume. The right-click menu shows elapsed recording time and controls for pausing, resuming and stopping. The global shortcut stops an active or paused recording.
5. The icon shows a saving state. The recording is saved in `~/Movies/Kap2` and opens in the editor.

Open **Preferences…** from the right-click menu or the toolbar’s **More Options** button to change appearance. Enable **System Audio** and **Microphone** independently in the same menus or in Preferences. The microphone uses the system default input. If microphone access is denied, open System Settings or choose **Continue Without Microphone**.

## Edit and export

Use the timeline's two handles to trim time; drag the preview's crop handles to select the picture area. Choose **MP4** or **GIF** and click **Export MP4** or **Export GIF**. GIF options include longest side, frame rate and an estimated file size. The exported file can be copied or opened from the editor. The original video is preserved.

Open **Recording History** from Preferences, the menu bar or the editor to browse thumbnails, durations and dates. Click **Edit** to reopen a recording. Time trim, picture crop, export format and GIF settings are saved separately for each video and restored after restarting Kap2. Existing MP4 recordings in `~/Movies/Kap2` are discovered automatically.

Choose **Open Video…** from the menu bar or drop an MP4 from Finder onto the menu bar icon, Preferences, history window or editor to add it to history and open it. Imported videos stay in their original location; keep the source files available. Kap2 stores file bookmarks to follow moves when macOS can resolve them, and reports unavailable or unreadable files without discarding saved edits.

History and editing settings are stored in `~/Library/Application Support/Kap2/history.json`. A detected source-file replacement resets its previous editing settings. An unreadable settings file is preserved and reported instead of silently overwritten.

## Recover an interrupted recording

Open **Recording Recovery** from Preferences or the menu bar. Kap2 also opens it on launch when an interrupted recording or failed save needs attention. Click **Recover** to join readable completed segments, **Retry Save** after a failure, or **Save As…** to choose another MP4 location. Successful recovery opens the editor and adds the result to history.

Session journals and segments are stored in `~/Movies/Kap2/.recovery`. A segment becomes recoverable only after ScreenCaptureKit reports that it finished writing. Unfinished, missing or damaged segments are excluded and reported. An unfinished tail can be unusable; Kap2 keeps it unchanged. Completed inputs are cleaned up only after the resulting video has been published and its completion recorded. Existing destination files are never overwritten.

Kap2 opens Recording Recovery when starting, pausing or stopping takes longer than 15 seconds. It keeps waiting for macOS to finish writing. Saving shows a delay message after 30 seconds without progress. **Cancel Save** allows another attempt once the save task settles. **Quit and Recover Later** keeps completed segments for the next launch. If macOS continues recording, use its purple recording control to stop it.

## Develop

Requires Apple Silicon, macOS 15 or newer, Node.js, Rust, and Apple Command Line Tools with a macOS 15 or newer SDK.

```sh
npm ci
npm run tauri dev
npm run tauri build -- --bundles app
```

Swift capture and editing code runs inside the app process. Grant screen recording permission to the packaged Kap2 app. For temporary local signing:

```sh
APPLE_SIGNING_IDENTITY=- npm run tauri build -- --bundles app --debug
```

## Validation

The regressions below require macOS and the Swift toolchain; media checks also require ffmpeg and ffprobe. Recovery tests kill a fixture process, restore completed segments, check exclusive publication and retry, and cover canceled/delayed saves, late completion, damaged/missing/unfinished segments and corrupt logs. They verify decoded video, duration, audio markers and timestamp order.

```sh
python3 scripts/verify-recording-recovery.py
python3 scripts/verify-recording-join.py
```

The history store regression covers per-video restoration, file identity, moved/replaced/missing files and corrupt-state preservation:

```sh
xcrun swiftc -swift-version 6 -target arm64-apple-macosx15.0 \
  src-tauri/native/RecordingLibrary.swift scripts/verify-history.swift \
  -o /tmp/kap2-verify-history
/tmp/kap2-verify-history
```
