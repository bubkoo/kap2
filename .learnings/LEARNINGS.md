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
