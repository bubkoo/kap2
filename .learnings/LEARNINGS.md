# Learnings

## [LRN-20261128-001] Link Swift capture code into the Tauri app

- **Category**: best_practice
- **Status**: applied
- **Area**: macOS recording

Use `xcrun swiftc -emit-library -static` to build the capture bridge for the same macOS deployment target as the app. The Mach-O link resolves Swift and Apple framework dependencies with the macOS SDK Swift library search path. Running capture inside Kap2 puts the permission request and app identity in one process and avoids delivering a separate architecture-specific helper.

The installed app launched and showed Kap2's permission-recovery dialog on macOS 26.5.2. Screen recording after granting permission still requires verification.

## [LRN-20261128-002] Keep one signed bundle for permission recovery and capture QA

- **Category**: best_practice
- **Status**: applied
- **Area**: macOS recording

Inspect the actual designated requirement with `codesign -d -r- Kap2.app`. The local ad-hoc bundle's requirement is a code-directory hash. A rebuilt bundle at the same path with the same bundle identifier can still need renewed recording permission. Reuse the exact signed bundle during a permission recovery and recording test series.

When the Settings toggle and the app disagree, check the ScreenCapture request in the TCC unified log. Kap2's re-test explicitly reported `Failed to match existing code requirement`; toggling the existing entry did not resolve the identity mismatch. Replace the stale entry with the exact signed bundle under test.

## [LRN-20261128-003] Keep SCRecordingOutput alive through system-driven stop

- **Category**: best_practice
- **Status**: applied
- **Area**: macOS recording

The ScreenCaptureKit unified log showed the system status item requesting stop, followed by `SCRecordingOutput dealloc` and deregistration before the writer's finish callback arrived. Retain the output in the active session and handle a successful system-driven finish by stopping the stream before publishing the file.

## [LRN-20261128-004] Round GIF cumulative timestamps

- **Category**: best_practice
- **Status**: applied
- **Area**: macOS export

GIF stores each frame delay in centiseconds. Rounding 24 identical 1/12-second delays yielded 1.92 seconds for a 2-second range. Derive each delay from adjacent rounded cumulative boundaries. The same 24-frame test then measured 2.000 seconds with matching first and last sampled colors.

## [LRN-20261128-005] Do not require both ScreenCaptureKit start signals to stop

- **Category**: best_practice
- **Status**: pending runtime validation
- **Area**: macOS recording

During dual-audio capture the recording output reported start and the file grew, but no stop call reached ScreenCaptureKit. The recorder had gated stop on both the stream start completion and output-start callback. The writer's start signal is sufficient to permit stopping. Provide a user-confirmed escape hatch if framework finalization remains unresponsive.

On this host, terminating the app process did not terminate its ScreenCaptureKit writer. `lsof` showed `replayd` retaining the temporary MP4 and file size continued increasing. Verify both the writer handle and file growth. App quit should request normal stop and wait for finalization before exiting.

A system-driven stop can finalize the output before `SCStreamDelegate` reports `systemStoppedStream (-3821)`. Treat the latter as a confirmed stream stop. Sending a second stop from generic failure cleanup can yield `-3808` and leave a fully decodable recording unpublished. Wait for both terminal events in either order.

## [LRN-20261128-006] Separate fixed first-frame GIF cost from sampled frames

- **Category**: best_practice
- **Status**: applied
- **Area**: GIF export

Scaling the entire sampled file by frame count overestimated one static clip by 137.10%. Encoding one first frame with the same writer and scaling only the remaining bytes reduced the error to 4.89%. The cost stayed within the 49-frame estimate budget across the six benchmark runs.

## [LRN-20261128-007] Use displayed video pixels as the crop coordinate space

- **Category**: best_practice
- **Status**: applied
- **Area**: macOS editor

Map pointer positions through the aspect-fit video rectangle to oriented source pixels. Reuse that rectangle for both AVVideoComposition consumers, and apply GIF scaling after the cropped render. Verified both exported formats against samples from the expected source offset, including a window resize with letterboxing.

## [LRN-20261128-008] Keep timeline hover independent of playback

- **Category**: best_practice
- **Status**: applied
- **Area**: macOS editor

Generate hover thumbnails with a separate AVAssetImageGenerator so previewing does not seek the AVPlayer. Cancel superseded frame requests on pointer movement or exit, and let pointer events pass through the thumbnail so it cannot obscure a crop handle. In the signed Kap2 build, the thumbnail showed 2.44 seconds while the playhead stayed at 0.58 seconds.

## [LRN-20261128-009] Map recording segment tracks explicitly when joining MP4

- **Category**: best_practice
- **Status**: verified with fixtures
- **Area**: macOS recording

Appending whole assets with AVMutableComposition.insertTimeRange created multiple competing video and audio tracks in a three-segment H.264/AAC fixture. Reuse destination tracks by media type and ordinal, insert each source interval at the shared segment cursor plus its track offset, and advance the cursor once per asset. Passthrough export then produced one 3.000-second video track and one 3.000-second AAC track, with matching color and tone in each segment. ScreenCaptureKit pause and resume still require signed-package verification.

A fixture with a shorter middle audio track exposed a further passthrough limitation. The composition retained its 100 ms empty interval, but decoding the exported AAC placed the next signal 100 ms early. Encoding the shared composition with AVAssetExportPresetHighestQuality preserved that interval as silence. `python3 scripts/verify-recording-join.py` checks two independent audio tracks, a delayed shorter input, and an audio-free middle segment. Both joined files decode with signal boundaries within 30 ms of the intended video timeline.

## [LRN-20261128-010] Force audio and video processing across capture segments

- **Category**: best_practice
- **Status**: verified with recorded segments
- **Area**: macOS recording

AVAssetExportPresetHighestQuality can still reuse compressed media. Three real ScreenCaptureKit segments exposed backwards video DTS at their joins and approximately 47 ms of cumulative microphone marker shift, although simpler encoded fixtures passed. Explicit AVMutableVideoComposition instructions, an invalid sourceTrackIDForFrameTiming with a 1/30-second frame duration, and AVMutableAudioMix parameters make both streams traverse the shared composition timeline. The same retained 38.72 seconds then decoded completely with strictly increasing video DTS. Across 48 flash/tone matches the difference was -20 to 40 ms. Microphone transients from all three source segments mapped within one 10 ms analysis interval of their expected output positions. The yellow paused scene and sustained 2,200 Hz pause markers were absent.

Keep this composition-only function outside the main actor. It owns its local mutable AVFoundation objects throughout sequential awaits and can call the asynchronous video composition factory under Swift 6 without sending a main-actor-isolated mutable composition to another executor.

## [LRN-20261128-011] Publish recording intent before calling native output APIs

- **Category**: best_practice
- **Status**: applied and runtime checked
- **Area**: macOS recording

Set pausing or resuming before removing or adding an SCRecordingOutput, and retain the new output before registering it. Roll back only while the same session remains in that transition. This keeps delegate processing consistent if callbacks arrive during a native call. A user reported an earlier pause opening the editor. Its system log showed a system-driven stream termination, but the app did not yet log its intent, so that failed attempt's full cause remains unproven.

The instrumented signed build recorded action=pause-toggle followed by pausing, output-finished, and paused. Continue and a second pause retained the same session. Two stop requests from paused then produced exactly one 30.066667-second MP4, removed its parts, and opened the editor. Keep session transitions and FFI action names in the recording log so a system stop and an app pause can be distinguished without inferring intent from framework completion events alone.

## [LRN-20261128-012] Guard editor resets while restoring per-video state

- **Category**: best_practice
- **Status**: applied
- **Area**: macOS editing history

Resetting the preview and timeline emits the same callbacks as user edits. Persist the previous source before switching, suspend persistence while loading and restoring the next source, and resume after all controls have been normalized. Gate asynchronous metadata completion by AVPlayerItem identity so an older load cannot restore its settings into a newly opened video. Flush pending debounced writes on switching, closing and quitting.

The signed app restored different time, crop, format and GIF settings for a legacy recording and a Finder-imported MP4 after a full process restart. File bookmarks preserve location changes when macOS resolves them; deduplication must pair file resource identity with volume identity.

## [LRN-20261128-013] Give a scrolling history list a top origin

- **Category**: best_practice
- **Status**: applied
- **Area**: AppKit history layout

An ordinary NSStackView document view uses a bottom origin. Populating it with newest-first history rows initially exposed the oldest end of the list. Use a flipped document view and explicitly scroll the clip view to zero after rebuilding. Keep thumbnail loads serial and cancel the previous load task during rebuilding, so repeated imports and history opens do not fan out decoding work.
