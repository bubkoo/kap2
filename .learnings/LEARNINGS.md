## [LRN-20261203-001] Kap2 native tests with Command Line Tools

**Logged:** 2026-12-03
**Priority:** medium
**Status:** active
**Area:** tests

### Summary

The Command Line Tools 26.2 installation ships `Testing.framework` outside SwiftPM's default framework search path. It also declares a Foundation cross-import overlay whose Swift module is absent in that installation. Full Xcode is the CI toolchain.

### Details

With Command Line Tools 26.2, add its framework search path and runtime path, disable cross-import overlays for the local build, and use the Swift Testing runner.

```sh
frameworks=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
KAP2_TEST_MEDIA=/absolute/path/to/fixture.mp4 xcrun swift test --package-path src-tauri \
  --disable-xctest -Xswiftc -F -Xswiftc "$frameworks" \
  -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
  -Xlinker -rpath -Xlinker "$frameworks"
```

### Suggested Action

Use the plain SwiftPM invocation under full Xcode. If a local Swift build reports duplicate localization resources, check whether its native test target is accidentally scanning Tauri's generated `target/` directory.

## [LRN-20261203-002] correction

**Logged**: 2026-12-03T11:38:21+08:00
**Priority**: medium
**Status**: promoted
**Area**: Kap2 development and verification

### Summary
Agent-led iteration means helping future agents understand and modify the repository.

### Details
The user clarified the intended development audience. Kap2 already had native regressions, but completing them locally required reconstructing workflow steps and fixture commands. The SwiftPM test target collected the native directory while the App build used a manually maintained Swift list.

### Suggested Action
Put durable ownership and design constraints in the architecture guide. Share one native runner across local and CI checks. Use PRs to retain the change rationale and validation evidence. Validate source discovery when moving files or changing the build boundary.

### Metadata
- Source: user_feedback
- Related Files: [AGENTS.md](../AGENTS.md), [architecture](../docs/architecture.md), [native runner](../scripts/verify-native.py)
- Pattern-Key: kap2-agent-led-repository-iteration

### Context Maintenance
- Scope: Kap2 native Swift sources and macOS regressions
- Authority: Repository build configuration, successful local native suite, and an isolated Cargo directory-watch test
- Revalidation: Recheck after changes to Swift source layout, Xcode tooling, or the installer fixture
- Validation: verified
- Last-Validated: 2026-12-03
- Evidence: [Cargo build](../src-tauri/build.rs) and [macOS workflow](../.github/workflows/macos.yml)

### Resolution
Documented the development routes and shared the locally exercised regression runner with CI. The packaged App also passed its offline contract checks.

## [LRN-20261203-003] best_practice

**Logged**: 2026-12-03T12:04:01+08:00
**Priority**: medium
**Status**: resolved
**Area**: native export

### Summary

Use the file publication point to decide how export cancellation affects history.

### Details

The disk export regression cancels its task immediately after the MP4 has been published. The share regression cancels while delivery is in progress and lets the delivery callback return. Both use a known event boundary, so scheduler timing cannot determine the test outcome.

### Suggested Action

When changing export task handling, simulate cancellation at each destination's completion boundary and assert the resulting file and history outcome.

### Metadata

- Source: investigation
- Related Files: [Editor](../src-tauri/native/Editor.swift), [export completion tests](../src-tauri/tests/ExportCompletionTests.swift)
- Pattern-Key: kap2-export-publication-cancellation

### Context Maintenance

- Scope: Kap2 desktop disk and plugin export
- Authority: Native regression against a published MP4 and an asynchronous delivery callback
- Revalidation: Rerun both regressions after changing the writer, delivery, or export job state
- Validation: verified
- Last-Validated: 2026-12-03
- Evidence: [ExportCompletionTests.swift](../src-tauri/tests/ExportCompletionTests.swift)

### Resolution

The editor preserves the successful disk result after publication and still checks cancellation across share delivery.

## [LRN-20261203-004] knowledge_gap

**Logged**: 2026-12-03T12:09:17+08:00
**Priority**: medium
**Status**: resolved
**Area**: macOS application verification

### Summary

Check the signed identity of the actual recorder process when testing screen access.

### Details

The installed app and the local build used the same bundle identifier with different ad hoc designated requirements. After the test build was added in System Settings, macOS 26.5.2 still matched the authorization record to the installed build. The test build continued to report missing access. A TCC log filtered to Kap2 reported the requirement mismatch.

### Suggested Action

Compare designated requirements using codesign -d -r-. To keep the installed grant while testing an ad hoc build, make an isolated QA copy with its own bundle identifier and authorize that copy in System Settings. Confirm that the exact running copy can open the picker before a recording test.

### Metadata

- Source: investigation
- Related Files: [macOS workflow](../.github/workflows/macos.yml), [permission preflight](../src-tauri/native/PermissionHelpPanel.swift)
- Pattern-Key: kap2-adhoc-parallel-screen-permission

### Context Maintenance

- Scope: Side-by-side Kap2 ad hoc builds on macOS 26.5.2
- Authority: Signing requirements, per-process system log, and packaged app permission result
- Revalidation: Check the next test bundle after re-signing or changing its identity
- Validation: verified
- Last-Validated: 2026-12-03
- Evidence: [permission preflight](../src-tauri/native/PermissionHelpPanel.swift)

### Resolution

Prepared a separate signed QA identity and confirmed that the installed app still has screen recording access. Authorization for the QA copy was deferred.

## [LRN-20261203-005] best_practice

**Logged**: 2026-12-03T12:18:25+08:00
**Priority**: medium
**Status**: resolved
**Area**: ScreenCaptureKit recording startup

### Summary

Keep the first complete frame until the encoder accepts it.

### Details

A static display can supply one complete frame and then report idle. If the first append sees a temporarily busy encoder, discarding that frame leaves the recorder waiting for another frame before it can signal that recording has started.

### Suggested Action

Test startup with one decoded frame and a readiness check that initially fails. Assert that recording starts and that the saved video decodes.

### Metadata

- Source: investigation
- Related Files: [screen writer](../src-tauri/native/ScreenRecordingWriter.swift), [native regression](../src-tauri/tests/ScreenRecordingWriterTests.swift)
- Pattern-Key: kap2-static-capture-first-frame

### Context Maintenance

- Scope: ScreenCaptureKit output feeding Kap2's AVAssetWriter
- Authority: Single-frame native runtime fixture and [Apple's idle frame status](https://developer.apple.com/documentation/screencapturekit/scframestatus/idle)
- Revalidation: Rerun the fixture after changing the first frame, input readiness or writer start sequence
- Validation: verified
- Last-Validated: 2026-12-03
- Evidence: [ScreenRecordingWriterTests.swift](../src-tauri/tests/ScreenRecordingWriterTests.swift)

### Resolution

Retry the retained first frame on the writer queue. The regression records a startup failure before the change and a decodable MP4 after it.

## [LRN-20261203-006] knowledge_gap

**Logged**: 2026-12-03T12:25:48+08:00
**Priority**: medium
**Status**: resolved
**Area**: AppKit recording overlay

### Summary

Place the stop panel inside both the selection and the usable screen area.

### Details

With 33 points reserved for the menu bar, a 43-point-high selection at the top edge left only 10 usable points. AppKit moved the panel below the menu bar and outside that selection. A larger selection kept the panel usable but lost its intended top inset.

### Suggested Action

Convert the usable AppKit screen rectangle to Quartz coordinates before clipping the selection. Verify the reserved menu bar, a Dock edge and the origin of an offset display.

### Metadata

- Source: investigation
- Related Files: [recording selection](../src-tauri/native/RegionPicker.swift), [geometry tests](../src-tauri/tests/RecordingSelectionOverlayTests.swift)
- Pattern-Key: kap2-stop-panel-visible-screen

### Context Maintenance

- Scope: Stop panel for area and window recordings
- Authority: AppKit window frame and [Apple’s visible frame documentation](https://developer.apple.com/documentation/appkit/nsscreen/visibleframe)
- Revalidation: Rerun the geometry tests and native click check after changing panel placement or window levels
- Validation: verified
- Last-Validated: 2026-12-03
- Evidence: [upstream validation](../docs/upstream-validation.md)

### Resolution

The panel now stays within the usable selection. The native fixture verified click-through, stop, focused Escape and removal of both overlay windows.

## [LRN-20261203-007] best_practice

**Logged**: 2026-12-03T12:31:19+08:00
**Priority**: medium
**Status**: resolved
**Area**: recording picker startup

### Summary

Show the recording controls while restoring the last selected window.

### Details

Restoring a previously recorded window required a fresh ScreenCaptureKit inventory before the picker was shown. The toolbar can render with window recording disabled while that lookup runs. Other modes remain available without risking a recording of an unrelated target.

### Suggested Action

Cancel a pending restore when the user changes mode, opens the window chooser or closes the picker. In a native fixture, suspend the lookup and release it after navigating away to verify that the late result is ignored.

### Metadata

- Source: investigation
- Related Files: [recorder](../src-tauri/native/Recorder.swift), [region picker](../src-tauri/native/RegionPicker.swift)
- Pattern-Key: kap2-deferred-window-picker-restore

### Context Maintenance

- Scope: Starting the picker after a successful window recording
- Authority: Native AppKit run using a suspended window lookup
- Revalidation: Repeat the suspended lookup checks after changing picker startup or mode switching
- Validation: verified
- Last-Validated: 2026-12-03
- Evidence: [upstream validation](../docs/upstream-validation.md)

### Resolution

The toolbar appears while the window is loading. The native fixture verified fallback to the available area and ignored delayed results after choosing full screen or dismissing the picker.

## [LRN-20261203-008] best_practice

**Logged**: 2026-12-03
**Priority**: medium
**Status**: resolved
**Area**: macOS desktop window routing

### Summary

Use Launch Services to exercise reopening and opening files through the same native entry points as the desktop App.

### Details

A running accessory App receives a reopen event on background opens. On this Mac, a foreground reopen activates the App before the callback. Opening a video while the recorder selection or permission panel is visible requires closing that panel when the video reaches the editor.

### Suggested Action

Run the desktop window regressions with a unique temporary bundle identity, a synthetic video and an isolated history directory. Confirm the panel is visible before opening the video. For Dock minimization, also check that a plain AppKit window reaches its minimized state in the same environment.

### Metadata

- Source: investigation
- Related Files: [window flow verifier](../scripts/verify-window-flow.swift), [recorder](../src-tauri/native/Recorder.swift)
- Pattern-Key: kap2-launch-services-window-regression

### Context Maintenance

- Scope: Foreground and background reopen events and editor imports on macOS
- Authority: Event delivery to the native verifier and window states read from the test process
- Revalidation: Run `npm run verify:native -- --desktop-windows` after changing reopen or file-open routing
- Validation: verified for reopen and import on macOS 26.5.2
- Last-Validated: 2026-12-03
- Evidence: [upstream validation](../docs/upstream-validation.md)

### Resolution

The verifier failed when the capture window dismissal was removed and passed with the repair. In packaged App `37e1a87c92fa`, the standard minimize button took window 13514 offscreen and a Launch Services reopen made the same window visible again. A foreground reopen from idle also displayed the permission guide, and opening the fixture dismissed it.

## [LRN-20261203-009] knowledge_gap

**Logged**: 2026-12-03
**Priority**: medium
**Status**: active
**Area**: ScreenCaptureKit window capture

### Summary

Validate window identity against a fresh inventory and inspect the decoded frames when testing overlapping windows.

### Details

A retained `SCWindow` returned the last image after the real window had closed and a fresh list had excluded it. With a synthetic preview failure, the chosen window ID survived selection and recording while its sibling was in front. Two captures nevertheless contained black tails. Later interleaved tests passed with and without pixel-buffer locking, so the locking experiment could not establish a fix.

### Suggested Action

Keep the capture target bound to the window ID and application process. When repeating the test, give the two windows distinct colors and decode every output frame. Compare capture status and pixel values before writing with the frames in the finished file.

### Metadata

- Source: investigation
- Related Files: [capture target](../src-tauri/native/CaptureTarget.swift), [window picker](../src-tauri/native/WindowPicker.swift), [screen writer](../src-tauri/native/ScreenRecordingWriter.swift)
- Pattern-Key: kap2-window-preview-and-capture-evidence

### Context Maintenance

- Scope: Single-window ScreenCaptureKit capture on macOS 26.5.2
- Authority: Two dedicated AppKit windows, ScreenCaptureKit snapshots, and decoded MP4 frame colors
- Revalidation: Repeat with a target behind a sibling and collect a stream trace when the black tail occurs
- Validation: verified window identity and preview fallback, intermittent black-frame trigger unresolved
- Last-Validated: 2026-12-03
- Evidence: [upstream validation](../docs/upstream-validation.md#window-preview-and-recording-retest)

## [LRN-20261203-010] best_practice

**Logged**: 2026-12-03
**Priority**: medium
**Status**: resolved
**Area**: Packaged macOS export verification

### Summary

Set the isolated profile at the app bundle launch boundary and verify handoff with a receiving app's document-open callback.

### Details

A GUI test tool relaunched a temporary copy through Launch Services after the original test process exited. The relaunched copy lacked the shell-provided profile and added a synthetic video to the primary history. That entry was removed by its exact ID and path. A fresh copy used `LSEnvironment` and a probe confirmed that App Support, Caches and Movies resolved inside the test profile on launch. [Apple Launch Services keys](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/LaunchServicesKeys.html)

The receiver verified the output with `FileManager.getRelationship`. The same path can appear under either `/var` or `/private/var`, so a string prefix rejected the first successful launch.

### Suggested Action

Check the live QA bundle ID and fixture window before sending UI actions. Use a disposable receiver that declares the expected document type and writes a receipt only after validating the output's directory. Match the receipt to the export history and decode the delivered file.

### Metadata

- Source: investigation
- Related Files: [editor](../src-tauri/native/Editor.swift), [export history](../src-tauri/native/ExportHistory.swift)
- Pattern-Key: kap2-packaged-export-handoff-isolation

### Context Maintenance

- Scope: Packaged arm64 file export and application handoff on macOS 26.5.2
- Authority: Launch Services profile probe, receiver document-open event, export history and complete MP4 decode
- Revalidation: Repeat the receipt and decode checks after changes to application selection or file delivery
- Validation: verified
- Last-Validated: 2026-12-03
- Evidence: [upstream validation](../docs/upstream-validation.md)

## [LRN-20261203-011] best_practice

**Logged**: 2026-12-03
**Priority**: medium
**Status**: resolved
**Area**: AppKit export result layout

### Summary

Set the default outer result window's aspect ratio independently of the media it previews.

### Details

The result window inherited the editor's height budget, so a near-square 1310 × 1516 clip filled a 760-point window. The sizing code now includes the footer and title bar when choosing a default landscape frame of at least 7:5 on a sufficiently wide screen. The video fits by source aspect ratio, and the title bar remains visible from conversion through the final result. Selecting `.fill` for the metadata stack keeps the file size aligned with the right edge of the footer.

Use separate AppKit progress indicators for waiting and encoding. On macOS 26.5.2, switching one indicator from indeterminate to determinate updated its accessibility value while the bar continued the animated sweep. Separate indicators made the visible fill advance from the left with the encoder's percentage.

### Suggested Action

Verify the packaged result with tall and small synthetic media. Measure the window and the visible media independently on Retina. Open the result and use Back to Editing to confirm that the original editor frame is restored.

### Metadata

- Source: investigation
- Related Files: [result view](../src-tauri/native/ExportResultView.swift), [editor](../src-tauri/native/Editor.swift), [layout tests](../src-tauri/tests/ExportResultLayoutTests.swift)
- Pattern-Key: kap2-result-viewport-sizing

### Context Maintenance

- Scope: Export result window on Apple Silicon macOS
- Authority: Isolated packaged app with synthetic media, captured layout, and decoded MP4
- Validation: A 1310 × 1516 clip produced a 1110 × 792 Retina window capture with the pointer over the footer and the title bar visible. Back to Editing restored 2080 × 1520. WebM reported 4%, 12%, 19%, and 30% in successive captures and the filled width increased in each. The size regression covers tall, wide and small sources. A prior small-fixture check measured a 320 × 180 clip at 320 × 180 screenshot pixels.
- Last-Validated: 2026-12-03

## [LRN-20261203-012] best_practice

**Logged**: 2026-12-03
**Priority**: medium
**Status**: resolved
**Area**: AppKit desktop regression

### Summary

Drive the minimized-window regression through one real reopen event and observe Kap2's restore independently of AppKit's default action.

### Details

The first minimize and restore succeeded. The old check then asked AppKit to minimize the same window again about a millisecond after `didDeminiaturize`. The second request produced no `willMiniaturize` or `didMiniaturize` notification. Waiting for the restore notification and invoking `performMiniaturize` separately produced the same result. The plain AppKit control restored successfully through Launch Services with its default behavior enabled.

### Suggested Action

Wait for the editor to enter the minimized state, then send a real Launch Services reopen. Keep the operating system's `hasVisibleWindows` argument and suppress the delegate's default action for that test event. AppKit counts a minimized window as visible for this callback. [Apple’s reopen delegate documentation](https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldhandlereopen(_:hasvisiblewindows:))

### Metadata

- Source: investigation
- Related Files: [desktop regression](../scripts/verify-window-flow.swift), [reopen handler](../src-tauri/native/Recorder.swift)
- Pattern-Key: kap2-minimized-editor-reopen-regression

### Context Maintenance

- Scope: AppKit desktop regression on Apple Silicon macOS 26.5.2
- Authority: Window notifications, a Launch Services reopen mapped to the production native handler, and an isolated build with the restore call removed
- Validation: Six desktop scenarios passed in three consecutive runs. Removing the native restore call failed the minimized-editor assertion.
- Last-Validated: 2026-12-03

## [LRN-20261203-013] performance

**Logged**: 2026-12-03
**Priority**: high
**Status**: resolved
**Area**: GIF export and size estimation

### Summary

Decode each GIF sample range in order with an asset reader to avoid repeatedly decoding from the same keyframe.

### Details

A 2.5-second trim starting at 11 seconds in a 16-second single-keyframe MP4 exceeded the three-second estimate limit on every run. Batch image generation and generator-native scaling still timed out. A sequential `AVAssetReaderVideoCompositionOutput` read the same frames in 0.09–0.25 seconds. The estimator and exporter share the frame reader and keep the original sampling ranges, GIF delay rounding and deadline.

### Suggested Action

Include a trim near the end of a single-keyframe video when testing exact video sampling. Check the exported frame count and the expected error on a longer sampled estimate.

### Metadata

- Source: investigation
- Related Files: [GIF export](../src-tauri/native/VideoExport.swift), [media regression](../scripts/verify-export.swift)
- Pattern-Key: kap2-gif-sequential-reading

### Context Maintenance

- Scope: Native GIF export on macOS 26.5.2
- Authority: Repeated timeout reproduction, full native regression and packaged App `5b928539052e`
- Validation: A late 75-frame estimate exactly matched the file. A cropped 96-frame case had 1.47% error. The packaged editor displayed 1.4 MB for a fully decodable 480-frame output of 1,424,428 bytes.
- Last-Validated: 2026-12-03

## [LRN-20261203-014] best_practice

**Logged**: 2026-12-03
**Priority**: medium
**Status**: resolved
**Area**: Git integration and macOS CI

### Summary

Compare the source checkout's tree with the corresponding commit on main before transferring pending changes.

### Details

The localization commit on the source branch and its cherry-pick on main had identical trees. Main also had separate CI, preview publishing, development skills, and SVG icon commits. A snapshot with the equivalent main commit as its parent let Git merge the pending changes without recording a second localization commit.

### Suggested Action

Review the integrated tree against the original snapshot before making topic commits. In the macOS workflow, retain the installation and publishing jobs when replacing inline regression commands with the shared native runner.

### Metadata

- Source: integration
- Related Files: [macOS workflow](../.github/workflows/macos.yml), [native runner](../scripts/verify-native.py)
- Pattern-Key: kap2-integrate-pending-work-on-main

### Context Maintenance

- Scope: Feature checkouts whose base changes have already landed on main
- Authority: Git tree comparison and the integrated workflow diff
- Validation: The integrated source matched the original snapshot. The workflow retained the preview and release jobs, and the architecture guide retained the private preview instructions.
- Last-Validated: 2026-12-03

## [LRN-20261203-016] best_practice

**Logged**: 2026-12-03
**Priority**: medium
**Status**: resolved
**Area**: Packaged macOS recording checks

### Summary

Use the stop panel's own window bounds when the accessibility snapshot focuses the recording overlay.

### Details

The stop control is a separate AppKit panel. The active recording overlay occupied 1728 × 1117 logical points, and Computer Use returned a 3456 × 2234 screenshot. Scaling the center of the stop panel into screenshot pixels hit the button and saved the intended window's video.

### Suggested Action

Filter Quartz window metadata by the running test app's PID and match the Stop Recording title. Convert the panel center relative to the snapshot window using the observed scale. Decode the resulting video and check the target color and source packet timestamps.

### Metadata

- Source: packaged app acceptance
- Related Files: [region picker](../src-tauri/native/RegionPicker.swift), [upstream validation](../docs/upstream-validation.md)
- Pattern-Key: kap2-packaged-stop-panel-retina-verification

### Context Maintenance

- Scope: Coordinate tests of the packaged AppKit stop control on Retina
- Validation: The button saved two recordings of the dedicated test window. Video and audio decoded, and source packet timestamps increased strictly.
- Last-Validated: 2026-12-03

## [LRN-20261203-017] best_practice

**Logged**: 2026-12-03
**Priority**: medium
**Status**: resolved
**Area**: Packaged macOS recording checks

### Summary

Use an opaque test fixture for display and area capture, with a watchdog tied to the isolated recorder.

### Details

The fixture used separate windows for the display and menu bar. It checked Window Server ordering before recording and quit the isolated recorder before exposing the desktop if another window covered the fixture. For area recording, the test read the stop panel's Quartz bounds and used the actual screenshot dimensions to map the click on Retina. The automation pointer was visible in eight frames around that click.

### Suggested Action

Decode the saved file at the original frame timestamps. Compare pixels at the selection edges and the stop button's location with the synthetic background. Inspect the click position for an automation pointer before attributing an artifact to the recorder.

### Metadata

- Source: packaged app acceptance
- Related Files: [upstream validation](../docs/upstream-validation.md), [region picker](../src-tauri/native/RegionPicker.swift)
- Pattern-Key: kap2-synthetic-display-recording-verification

### Context Maintenance

- Scope: Packaged area and full-display recording on macOS 26.5.2
- Validation: The 960 × 600 area clip and the 3456 × 2234 full-display clip both decoded in full. Both kept the stop button out of the recorded video.
- Last-Validated: 2026-12-03

## [LRN-20261203-018] best_practice

**Logged**: 2026-12-03
**Priority**: medium
**Status**: resolved
**Area**: Native FFmpeg export

### Summary

Use an unsupported Mach-O architecture to reproduce a process launch failure on an Apple Silicon test host.

### Details

A PowerPC executable header placed first in a private test PATH caused macOS to return `EBADARCH` (86) even with Rosetta installed. WebM and APNG could then verify fallback through the real export entry. Passing PATH explicitly to Launch Services and reading it back from the running test process verified the environment for the packaged check.

### Suggested Action

Confirm the first candidate's launch error and trace the runnable candidate invoked by the packaged app. Check that a process which starts and writes partial output can still report its encoder error and preserve the existing destination.

### Metadata

- Source: export compatibility regression
- Related Files: [external tool runner](../src-tauri/native/ExternalTool.swift), [native verification](../scripts/verify-native.py)
- Pattern-Key: kap2-ffmpeg-incompatible-executable-fallback

### Context Maintenance

- Scope: WebM and APNG export on Apple Silicon macOS 26.5.2
- Validation: The regression reproduced error 86 before the fix. Build `fc2af491a054` used the second candidate to save two 320 × 180 exports. All 48 frames decoded in each.
- Last-Validated: 2026-12-03

## [LRN-20261203-019] best_practice

**Logged**: 2026-12-03
**Priority**: medium
**Status**: resolved
**Area**: Editor frame previews

### Summary

Keep the editor's shared image generator on the main actor when requesting hover frames.

### Details

Xcode 27 rejected passing the shared generator to the concurrent `image(at:)` method. The editor now enqueues the callback-based request on the same actor that cancels pending generations. Its continuation returns only the decoded image to the waiting task.

### Suggested Action

Compile against the current SDK and check that a rapid timeline change shows the newest frame. Verify that canceling the preview clears the thumbnail.

### Metadata

- Source: macOS 27 compatibility run
- Related Files: [editor](../src-tauri/native/Editor.swift), [upstream validation](../docs/upstream-validation.md)
- Pattern-Key: kap2-editor-isolate-hover-image-generator

### Context Maintenance

- Scope: Xcode 27.1 and packaged App behavior on macOS 26.5.2
- Validation: The second hosted run passed native compilation and tests. The packaged editor showed two distinct expected frames and hid the thumbnail after a keyboard seek.
- Last-Validated: 2026-12-03

## [LRN-20261203-020] best_practice

**Logged**: 2026-12-03
**Priority**: medium
**Status**: resolved
**Area**: macOS release packaging

### Summary

Check the Mach-O string table alignment when macOS 27 reports a present Rust proc macro as a missing crate.

### Details

The pinned Rust toolchain produced a release `zerofrom_derive` dylib with an `LC_SYMTAB.stroff` of `0x26fec4`. The same compiler produced an aligned offset of `0x2a8798` after setting `strip = "none"` on release build dependencies. [Rust loader issue](https://github.com/rust-lang/rust/issues/157750)

### Suggested Action

Compare the old and new dylibs and validate a full DMG build on macOS 27 with the pinned compiler.

### Metadata

- Source: hosted macOS 27 release build and local Mach-O inspection
- Related Files: [Cargo package profile](../src-tauri/Cargo.toml), [upstream validation](../docs/upstream-validation.md)
- Pattern-Key: kap2-macos27-proc-macro-linkedit-alignment

### Context Maintenance

- Scope: Rust 1.93 release build dependencies on Apple Silicon macOS 27
- Validation: The local Mach-O comparison confirmed 8-byte alignment after the profile change. The resulting signed App passed the offline MCP checks. The macOS 27.0.1 runner built the DMG with Rust 1.93 and passed the installation check.
- Last-Validated: 2026-12-04

## [LRN-20261204-021] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Native FFmpeg export

### Summary

Verify each audio stream when exporting recordings that contain separate system and microphone tracks.

### Details

The fragmented recording preserved both audio tracks. FFmpeg's first-track selector exported only one of them in AV1 and WebM. Mapping all audio streams retains both and still handles recordings with no audio.

### Suggested Action

Use a two-tone fixture, count output audio streams, and decode each one. Check that the mute option silences every exported track.

### Metadata

- Source: packaged audio retest and native export regression
- Related Files: [video export](../src-tauri/native/VideoExport.swift), [native verification](../scripts/verify-native.py)
- Pattern-Key: kap2-ffmpeg-preserve-audio-streams

### Context Maintenance

- Scope: AV1 and WebM export from multi-track recordings
- Validation: The old AV1 export retained one track. Both updated formats retained two decodable tracks and muted both when requested.
- Last-Validated: 2026-12-04
