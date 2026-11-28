# Recording history and restored editing

Validated on 2026-11-28, macOS 26.5.2, Apple Silicon, using the temporarily signed Tauri debug bundle.

Validated executable SHA-256: `7783414298f5ce4faf7db80425d7c2b7800329103e511d2f767e1a8db1f28a5e`. Ad-hoc signature CDHash: `f411a2c9f500fe21e4849f52ff2ade2d733019e3`.

## Behavior

- Recording History is available from the Kap2 panel, menu bar and editor. It discovers existing visible MP4 files in `~/Movies/Kap2`, with thumbnails, durations and English dates, newest additions first.
- Each source has its own time selection, picture crop, export format, GIF longest side and frame rate. Settings use an atomic JSON document in `~/Library/Application Support/Kap2/history.json` and flush on switching, closing and quitting.
- Finder drops are handled by Tauri for the main panel and AppKit for the history window and editor. Import MP4 also accepts multiple selections. Imported files are referenced in place, with bookmarks to resolve moves when possible; video data is not copied into the library.
- File identity includes its volume. A detected file-size or modification-date change resets previous edits. Unavailable sources and persistence errors are reported, and corrupt history data is preserved rather than overwritten.
- App-owned controls, menus, accessibility labels and messages are English. The web document language and bundle localization are English. Native history and editor windows use dark Aqua, rounded panels and purple selection accents. The capture toolbar fits its contents to accommodate longer English labels.

## Signed app acceptance

The existing recording `Kap2-2026-11-28T08-23-35-7AD2AED9.mp4` was opened from history. A separate 640 × 360, four-second H.264/AAC fixture named `external.mp4` was dragged from Finder into Recording History by the user and opened automatically. The resulting history had 31 legacy recordings plus this imported video.

| Source | Restored time range | Restored crop, in source pixels | Export format | GIF side / rate |
| --- | --- | --- | --- | --- |
| Legacy recording | 0.998974–4.000700 s | x=180, y=126, 1100 × 778 | GIF | 360 px / 8 fps |
| Imported MP4 | 0.500000–2.500000 s | x=64, y=32, 480 × 280 | MP4 | 480 px / 16 fps |

Both sets of edits remained independent when switching between videos. Kap2 was quit with Command-Q, confirmed no longer running, and relaunched from the final signed bundle. Opening each entry restored the saved selection, crop and format. Switching the imported video's format to GIF also exposed its restored 480 px / 16 fps options. The persisted settings matched the pre-quit snapshot exactly.

- The legacy recording exported as a 360 × 254 GIF with 25 frames and a measured duration of 3.000 seconds. Its size was 13,119 bytes; the editor displayed approximately 13 KB. Start, middle and last samples were compared with the selected source crop. The stationary white strip began at output row 215 in both the source reference and exported GIF, verifying the restored vertical crop.
- The imported video exported as 480 × 280 H.264/AAC MP4, 60 frames and exactly 2.000 seconds for both video and audio. Searching candidate source frames and crop origins matched frame 15 (0.5 seconds), x=64, y=32. The audio contained the expected 900 Hz signal. Both outputs decoded completely without errors.
- Both source videos retained their original SHA-256 hashes after editing, quitting, reopening and exporting.
- The imported fixture was temporarily made unreadable. History displayed **Video unavailable. Check its location and format.** Clicking Edit displayed **Video unavailable. Check its location and file permissions.** Restoring readability reopened the video with the same settings. Playback advanced from the restored range start and stopped at its end.

Color conversion and GIF quantization differ between AVFoundation and ffmpeg, so the crop check used spatial alignment in addition to decoded RGB comparisons. Test media, accessibility snapshots and numerical evidence remain local.

## Automated checks

- `npm run build`
- `cargo fmt --check`
- Swift 6 type-check of every native source for `arm64-apple-macosx15.0`
- `scripts/verify-history.swift`: two independent editing states across store reloads; repeated, symbolic-link and hard-link imports; bookmark recovery after a move and another reload; source replacement resetting edits; missing-file rejection; corrupt history preserved without overwrite.
- `APPLE_SIGNING_IDENTITY=- npm run tauri build -- --debug --bundles app --ci`
- `codesign --verify --strict` and `plutil -lint`
- No Chinese text in app-owned UI sources or usage-description strings; `index.html` declares `lang="en"`.
