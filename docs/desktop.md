# Kap2 Desktop Guide

## Record

1. Click the Kap2 menu bar icon or press `⌥⇧R` to open the recording toolbar. Grant screen recording access when prompted.
2. Area mode restores the most recent available recording area or starts with a centered selection. Drag inside the area to move it, or drag any of its eight handles to resize it, including across the opposite edge. The crop button opens size and position fields, recent areas, and aspect ratio presets. **Guides** offers **3 × 3 Grid**, **Crosshair**, and **None**. Hold Shift to constrain proportions or Option to resize from the center. Use the window button to choose a window from its preview or the full screen button to select a display. Kap2 brings the selected window forward. If macOS requests Accessibility access, grant it in System Settings and return to Kap2 to bring the selected window forward.
3. Click the red **Record** button or press Return to start. The countdown shows any active global shortcuts for stopping and pausing or resuming the recording. Press Esc to cancel the current step. It cancels the countdown, closes the window picker, discards an unfinished size or position edit, reverts an active area drag, or collapses **Area Options**. Press Esc from the recording toolbar to close the selection.
4. During recording the Kap2 menu bar icon has a pulsing red center, or a steady dot when Reduce Motion is on. Click it to stop or Option-click to pause. When paused, click it to resume. Screen recordings also show a stop button at the upper right of the selected display, window, or area. For small selections, the button sits just outside the selection. With that control focused, press Esc to stop. The right-click menu shows elapsed time and recording controls. The global shortcut stops an active or paused recording. macOS also displays a system stop control during screen recording.
5. The icon shows a saving state. The recording is saved in `~/Movies/Kap2` and opens in the editor.

Open Kap2 again from Finder while it is idle in the menu bar to show the recording toolbar. If the editor is minimized, Kap2 restores it first.

Choose **Camera Only…** from the recording menu to record a camera. Select a camera and a microphone, or choose **None** for the microphone. The same menu bar controls pause, resume and stop the recording.

Choose **USB Device…** to record an iPhone or iPad screen. Connect and unlock the device with a USB data cable, then trust the Mac if prompted. Select the device and click **Record**. If the device disconnects during recording, completed segments are available in **Recording Recovery**.

Choose **Discard Recording…** from the recording menu to end an active or paused recording and move its segments to the Trash after confirmation. Use `⌘D` while Kap2 is the active app.

Open **Preferences…** from the right-click menu or the toolbar’s **More Options** button. Set cursor visibility, click highlights and the 30 or 60 FPS screen capture rate in **Recording**. Enable **System Audio** and **Microphone** independently, or choose a microphone from the menu or Preferences. Kap2 uses the system default input when the preferred device is disconnected and reports an error when neither input is available. If microphone access is denied, open System Settings or choose **Continue Without Microphone** for the current recording.

**General** includes appearance, global recording shortcuts and **Start Automatically**. Assign a separate pause and resume shortcut if you need it. **Shortcuts by Window** lists the local commands. Press `1`, `2` or `3` to select Area, Window or Full Screen from the recording toolbar. Press `⌘R` to refresh USB devices.

## Edit and export

The filmstrip appears when a recording opens in the editor. Click the ruler or the filmstrip to seek. Hover over the filmstrip to preview a frame, or drag the handles to trim. Option-drag inside the selected range to move the whole cut. Press Escape to cancel a drag. Undo and redo apply to committed trim changes.

Press Space to play or pause. Use Left and Right to step through the source at its frame rate. Hold Option to adjust the start, or Shift to adjust the end. Press I or O to set the corresponding endpoint at the playhead. Use the zoom buttons, pinch on a trackpad, or hold Command while scrolling to zoom around the pointer. **Fit** returns to the whole source.

Playback loops over the selected time range while the editor is in focus. The editor previews and exports the whole frame at the selected output size. Use the speaker control to mute preview and export audio.

Set the output size using either linked pixel field or a percentage preset, then set the frame rate. Choose MP4 (H.264, H.265 or AV1), WebM, GIF or APNG. GIF shows an estimated file size when no editing plugin is selected. **Loop** controls playback repetition for GIF and APNG. Choose **Save to Disk**, **Copy to Clipboard**, **Open With…**, or an installed share plugin, then click **Convert** or press `⌘↩`.

**Save to Disk** writes to the folder in **Preferences → Export**. The filename defaults to `source-edited.mp4` for an MP4, then `source-edited 2.mp4` if that name already exists. Click **Save As…** beside **Convert** or press `⌘⇧↩` to enter a different name or choose a location. If the default folder is unavailable, Kap2 asks where to save.

Each video opens in its own editor, and each conversion opens its own result window. **Back to Editing** brings the source editor forward. Press Esc during a conversion to cancel it. In a finished result, use Space to toggle playback, `⌘C` to copy the file, Return to open it or Esc to return to editing.

Use the **Export** preferences to set the default save folder, animation looping and lossy GIF compression. The **Export History** window lists conversion outcomes and provides actions for the exported file or the original recording.

AV1, WebM and APNG use a separate FFmpeg installation. On Apple Silicon, install it with `brew install ffmpeg`. Kap2 looks for FFmpeg in its tools directory, on PATH and in Homebrew's standard locations. [Homebrew FFmpeg](https://formulae.brew.sh/formula/ffmpeg)

AV1 uses SVT-AV1 or libaom. For a width or height below 64 pixels, install a build with libaom, such as `brew install ffmpeg-full`. Kap2 checks the Homebrew `ffmpeg-full` directory and selects the first FFmpeg with a compatible AV1 encoder. [Homebrew FFmpeg Full](https://formulae.brew.sh/formula/ffmpeg-full)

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

## Language

Choose System Default, English, or Simplified Chinese in Kap2 under **Preferences → General → Language**. Quit and reopen Kap2 to apply a language change. System Default follows macOS, including any language chosen for Kap2 under System Settings → General → Language & Region → Applications.

Translations live in the shared JSON catalogs under `src/locales`. The build prepares macOS language resources from the same catalogs. Run `npm run check:localization` to verify translation keys and placeholders.
