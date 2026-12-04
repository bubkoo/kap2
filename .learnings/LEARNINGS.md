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

A running accessory App receives a reopen event on background opens. A foreground open can activate Kap2 and then lose focus to another app before Launch Services delivers the callback. The native handler sees an inactive app and leaves the capture windows closed. Opening a video while the recorder selection or permission panel is visible requires closing that panel when the video reaches the editor.

### Suggested Action

Run the desktop window regressions with a unique temporary bundle identity, a synthetic video and an isolated history directory. Confirm the panel is visible before opening the video. Replay a run with fresh fixtures only when AppKit reports that a different application took the foreground during a focus-dependent check. Verify conversion preview loading independently of the window's key status. For Dock minimization, also check that a plain AppKit window reaches its minimized state in the same environment.

### Metadata

- Source: investigation
- Related Files: [window flow verifier](../scripts/verify-window-flow.swift), [recorder](../src-tauri/native/Recorder.swift)
- Pattern-Key: kap2-launch-services-window-regression

### Context Maintenance

- Scope: Foreground and background reopen events and editor imports on macOS
- Authority: Event delivery to the native verifier and window states read from the test process
- Revalidation: Run `npm run verify:native -- --desktop-windows` after changing reopen or file-open routing
- Validation: foreground loss reproduced between activation and reopen, and the desktop suite passed after replaying in a fresh bundle on macOS 26.5.2
- Last-Validated: 2026-12-04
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

## [LRN-20261204-022] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: AppKit editor accessibility

### Summary

Expose separately adjustable controls for a custom-drawn timeline through child views backed by the same edit state.

### Details

SwiftPM's Swift 6 build rejected sending a custom `NSAccessibilityElement` through an actor hop from its Objective-C overrides. Main-actor `NSView` children expose the playhead and trim endpoints as sliders. Their hit tests defer pointer handling to the filmstrip, so accessibility actions and pointer gestures use the same edit callbacks.

### Suggested Action

Use the strict package build to verify actor isolation. In the native editor test, exercise a pointer drag and then set the playhead and trim through accessibility before exporting the selected range.

### Metadata

- Source: native timeline implementation and desktop verification
- Related Files: [editor timeline](../src-tauri/native/EditorTimeline.swift), [window verification](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-appkit-timeline-accessibility-actions

### Context Maintenance

- Scope: Custom-drawn recording timeline on Swift 6 and AppKit
- Validation: The native suite passed. The desktop check decoded the filmstrip, verified drag and undo, and exported the three-second trim selected by the same model.
- Last-Validated: 2026-12-04

## [LRN-20261204-023] performance

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Native timeline thumbnails

### Summary

Timeline zoom can discard visible thumbnail coverage while the existing cache still contains frames for the same source.

### Details

Zoom changes the number of filmstrip tiles and recalculates every sample time. The renderer requests those exact time keys and redraws before the asynchronous batch starts. An isolated 15-second source had 16 visible tiles at Fit, zero painted tiles immediately after zoom, and all 16 painted at the next complete sample about 119 ms later.

### Suggested Action

Reuse same-source thumbnails by timeline time while a more detailed set decodes. Measure coverage immediately after a zoom and after the batch settles. Verify a source change clears previous coverage and hover previews still request their own frame.

### Metadata

- Source: AppKit bitmap coverage probe with a synthetic video
- Related Files: [timeline projection](../src-tauri/native/TimelineEditing.swift), [filmstrip renderer](../src-tauri/native/EditorTimeline.swift), [frame cache](../src-tauri/native/TimelineFrames.swift)
- Pattern-Key: kap2-zoom-preserve-filmstrip-coverage

### Context Maintenance

- Scope: Zooming a ready filmstrip in the recording editor
- Validation: The AppKit regression failed on the original implementation and passed with the fallback. The 15-second probe kept all 16 visible tiles through consecutive zooms. It verified 17 new samples replaced their fallback images and a source switch discarded all old pixels before drawing new frames.
- Last-Validated: 2026-12-04

## [LRN-20261204-024] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Native timeline trim

### Summary

The trim frame and its handles should share the same source-time boundaries for drawing, hit testing, and accessibility.

### Details

The old thin outer stroke appeared only when the timeline was first responder. A visual width change and a drag target change are separate decisions. The narrow handles draw at 10 points while the drag target retains 12 points and the grab offset remains relative to the true trim time. At a zoomed viewport edge, the outline continues horizontally and only shows a rounded end or grip if that trim boundary is visible.

### Suggested Action

Compare focused and unfocused AppKit snapshots when checking for an extra border. Drag the outer part of each handle in the desktop regression so a visible area outside the old hit target cannot go untested.

### Metadata

- Source: User reference and AppKit trim style probe
- Related Files: [timeline view](../src-tauri/native/EditorTimeline.swift), [window flow regression](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-native-trim-frame-matches-hit-target

### Context Maintenance

- Scope: Editor filmstrip trim controls
- Validation: Focused and unfocused snapshots matched at 512 and 1000 points. The desktop check dragged both 10-point handles from 11 points outside their time boundary and exported the selected three seconds.
- Last-Validated: 2026-12-04

## [LRN-20261204-025] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: AppKit visual verification

### Summary

Use the rendered PNG's embedded ICC profile when comparing an AppKit snapshot to an sRGB reference.

### Details

The timeline's sRGB blue appeared numerically different when the probe converted the result of `NSBitmapImageRep.colorAt` directly. Converting the rendered PNG from its embedded Display profile gave `#0F7EFE` for the intended `#0F7EFF`. The source is color-managed, and the working display channels alone do not describe the intended sRGB color.

### Suggested Action

Use bitmap comparisons for geometry and relative colors. For an exact screenshot color, convert its embedded profile to sRGB and allow one channel value for display quantization.

### Metadata

- Source: Local AppKit color sampling at 512 and 1000 points
- Related Files: [timeline view](../src-tauri/native/EditorTimeline.swift)
- Pattern-Key: kap2-appkit-snapshot-color-profile

## [LRN-20261204-026] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Settings migration and test isolation

### Summary

Test a user-wide settings file with an isolated home as well as a unique bundle identifier.

### Details

A unique bundle ID separates legacy UserDefaults, but the versioned settings file resolves through the user's Application Support directory. The localization probe now sets an isolated home and checks the resolved directory before changing a preference. Small Swift probes that compile localization directly also need the settings and shortcut value types.

### Suggested Action

Check the import with legacy defaults and then reopen the settings in a separate process. Include a real export folder bookmark in the fixture and validate the resulting JSON against the checked-in schema.

### Metadata

- Source: Native desktop, localization, and cross-process settings verification
- Related Files: [settings store](../src-tauri/native/SettingsStore.swift), [localization probe](../scripts/verify-localizations.py)
- Pattern-Key: kap2-user-settings-test-isolation

## [LRN-20261204-027] best_practice

**Logged**: 2026-12-04
**Priority**: high
**Status**: resolved
**Area**: Local macOS signing and Screen Recording

### Summary

Use the same certificate and designated requirement when replacing a locally installed Kap2.

### Details

The login Keychain's dedicated self-signed identity was absent from `security find-identity -v -p codesigning`. Signing by its leaf fingerprint with `--timestamp=none` worked. An explicit requirement for `codesign --verify` must use `-R=` so it is parsed as an inline requirement. Local packaging bundles the app with `--no-sign`, applies the dedicated signature and verifies it before installation.

### Suggested Action

Verify that each bundle satisfies the other's designated requirement and that the builds have different CDHashes. Grant access to the first installed bundle and verify the second immediately after updating. Exercise a real capture against a synthetic window and compare the complete settings document across both launches.

When checking the designated requirement from a subprocess, search both output streams. `codesign -d -r-` can put `designated =>` on stdout while the diagnostic lines go to stderr.

### Metadata

- Source: Apple Silicon macOS local update from 0.1.0 to 0.1.1
- Validation: Same certificate and designated requirement, distinct CDHashes, 19 settings preserved, and 2.053-second H.264 capture decoded successfully after updating.
- Related Files: [local signing](../scripts/local-signing.sh), [package script](../scripts/package-macos.sh), [local installer](../scripts/install-local.sh)
- Pattern-Key: kap2-local-signing-screen-recording-continuity

## [LRN-20261204-028] best_practice

**Logged**: 2026-12-04
**Priority**: high
**Status**: resolved
**Area**: AppKit cursor tracking

### Summary

Bound cursor rectangles and tracking areas to the view's hit region.

### Details

With clipping disabled on modern AppKit, an 82 × 29 point button reported a visible rectangle of 230 × 182 points. Registering that rectangle extended the cursor region over adjacent controls. Use the intersection of `bounds` and `visibleRect` for cursor rectangles and pointer tracking. Use the same hit test for custom hover and drag targets.

### Suggested Action

Probe the registration rectangle when validating native controls. Cover a disabled control, pointer movement beyond a custom view, and floating controls whose windows never become key. Use active-always mouse tracking for a floating control that must respond while another app is active.

### Metadata

- Source: AppKit cursor probes on macOS 26 and the [Apple NSView clipping documentation](https://developer.apple.com/documentation/appkit/nsview/clipstobounds)
- Related Files: [action controls](../src-tauri/native/ActionControls.swift), [editor timeline](../src-tauri/native/EditorTimeline.swift), [desktop regression](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-appkit-cursor-bounds-and-nonkey-panels

## [LRN-20261204-029] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: macOS Files & Folders authorization

### Summary

Follow the Documents authorization request across process launches before changing history behavior.

### Details

Opening Recording History checks and previews files saved in its index, including files outside the recording directory. Documents is a separate TCC service. The first logged Documents request from the fixed-certificate build encountered a mismatch with the existing code requirement and prompted for approval. After approval, a new process from the same installed bundle received access with no prompt.

### Suggested Action

Correlate the TCC context, attribution, prompting, and result for a particular service using the request ID. Check the installed application path and designated requirement independently. Count protected-folder paths by directory without opening or logging the individual files.

### Metadata

- Source: Local macOS `SystemPolicyDocumentsFolder` logs and installed signature verification
- Related Files: [recording history](../src-tauri/native/RecordingLibrary.swift), [local signing](../scripts/local-signing.sh)
- Pattern-Key: kap2-documents-tcc-across-relaunch

## [LRN-20261204-030] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Editor playback and timeline gestures

### Summary

Treat a completed pointer seek as a playback intent change.

### Details

Beginning a timeline gesture already pauses the player while the drag is active. The editor still intends to play, so an ordinary gesture completion restarts playback at the timeline position. The dedicated seek completion event clears that intent before syncing the player to the final position. Trim gestures and canceled seeks use the ordinary completion path.

### Suggested Action

Test a click while the native player is advancing. After release, wait for playback to settle and check that the timeline stays at the clicked position and Play can resume from there.

### Metadata

- Source: Native window check reproduced the automatic resume before the change and passed afterward.
- Related Files: [timeline gestures](../src-tauri/native/EditorTimeline.swift), [editor playback](../src-tauri/native/Editor.swift), [desktop regression](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-pause-after-completed-pointer-seek

## [LRN-20261204-031] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Editor trim history

### Summary

Refresh undo and redo controls after the undo manager finishes the operation.

### Details

On macOS, both `canUndo` and `canRedo` were true inside the undo and redo callbacks of a one-edit probe. The completed state was available in `Notification.Name.NSUndoManagerDidUndoChange` and `Notification.Name.NSUndoManagerDidRedoChange`. Restore only the saved trim bounds so either direction can keep the active playhead, including a playhead outside the restored interval.

### Suggested Action

Check button availability after both history directions and after a new edit discards redo. Move the playhead independently before undoing a trim so the regression test can detect an unintended seek.

### Metadata

- Source: Local Swift `UndoManager` probe and native editor window regression
- Related Files: [editor controls](../src-tauri/native/Editor.swift), [timeline history](../src-tauri/native/EditorTimeline.swift), [desktop regression](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-trim-history-range-and-completion-state

## [LRN-20261204-032] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Timeline trim and preview synchronization

### Summary

Keep the playhead independent of a draft trim and check it against the committed range.

### Details

The same selection setter handled all three handles and copied the trim handle time into the playhead. The draft now changes only the selected bounds. A committed trim moves an excluded playhead to the in point. Range-only playback updates leave the player's current frame in place. Undo and redo restore bounds with the current playhead.

### Suggested Action

Assert the playhead both before mouse-up and after commit. Use an in-range left drag and an excluding right drag, and wait for the native preview to reach the in point. Reacquire the test editor's key window before testing Play because playback is conditional on window focus.

### Metadata

- Source: Native editor window regression and a failing Swift probe of both trim handles
- Related Files: [timeline selection](../src-tauri/native/TimelineEditing.swift), [trim gestures](../src-tauri/native/EditorTimeline.swift), [window regression](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-preserve-playhead-until-trim-commit

## [LRN-20261204-033] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Recording mask and countdown

### Summary

Carry the selection shade into the recording overlay and start its fade on the final countdown tick.

### Details

The recording overlay takes over before the countdown starts, so assigning the recording opacity in its initializer brightens the screen too early. Initialize both surfaces at the selection opacity. The countdown passes its remaining wall time on the final tick. Animate the four shaded pieces' opacity independently of the outline, and prepare hidden display surfaces so a tracked window can move between displays with the same shade.

### Suggested Action

Verify the mask at the second tick, its presentation opacity during the final tick, and the final recording opacity. The countdown-disabled path sets the recording shade immediately.

### Metadata

- Source: Native countdown and selection overlay window regression
- Related Files: [countdown](../src-tauri/native/RecordingCountdown.swift), [overlay](../src-tauri/native/RegionPicker.swift), [recorder](../src-tauri/native/Recorder.swift)
- Pattern-Key: kap2-final-countdown-mask-fade

## [LRN-20261204-034] knowledge_gap

**Logged**: 2026-12-04
**Priority**: medium
**Status**: pending
**Area**: Editor preview sizing

### Summary

Check the physical pixel cap when a small source leaves large margins in the editor.

### Details

A 960 × 504 source was displayed at exactly 960 × 504 physical pixels inside a 2080 × 1520 Retina editor. The preview fit helper caps the scale at one backing pixel per source pixel. The export result also uses this helper when calculating its preferred window size, so a global cap change would also resize that window.

### Metadata

- Source: Pixel measurement of the editor screenshot and the preview sizing code
- Related Files: [video preview](../src-tauri/native/VideoPreview.swift), [result layout](../src-tauri/native/ExportResultView.swift)
- Pattern-Key: kap2-editor-preview-pixel-fit-cap

## [LRN-20261204-035] knowledge_gap

**Logged**: 2026-12-04
**Priority**: low
**Status**: resolved
**Area**: Recording alignment guides

### Summary

Measure guide strokes in backing pixels before deciding whether the opacity or the geometry is too strong.

### Details

The grid and crosshair share a 1.5-point white stroke and a narrower dashed dark stroke. At 2× scale the white stroke nominally spans three pixels. The screenshot showed four affected pixels on black content because of antialiasing at fractional positions. A one-backing-pixel stroke centered on a backing pixel can keep the alignment marks thin and crisp.

The native window check renders both guides into a bitmap and verifies that each axis occupies one backing pixel away from crossings.

### Metadata

- Source: Pixel measurement of the user's selection screenshot and the AppKit guide drawing code
- Related Files: [selection drawing](../src-tauri/native/RegionPicker.swift)
- Pattern-Key: kap2-guide-stroke-backing-pixels

## [LRN-20261204-036] knowledge_gap

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: macOS window lifecycle

### Summary

Scope Dock Quit to its Apple Event sender and preserve AppKit's quit handler for other requests.

### Details

The Dock's ordinary Quit command delivered a quit Apple Event from `com.apple.dock` with no quit reason. A real Dock click in a two-window test app closed only the front editor through the new handler. An `NSRunningApplication.terminate()` request reached AppKit's original handler. AppKit installs that handler during launch. The Dock can leave the app without a main or key window, so use the ordered windows as a fallback. AppKit's `canBecomeMain` also depends on visibility. Test minimized windows with `isMiniaturized`.

### Metadata

- Source: Apple Event probe, two-window Dock test, and Launch Services reopen regression
- Related Files: [Dock handling](../src-tauri/native/DockQuit.swift), [window flow](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-dock-quit-apple-event-sender

## [LRN-20261204-037] knowledge_gap

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: History window opening

### Summary

Measure full native row layout separately from history parsing, filesystem checks, and thumbnail decoding.

### Details

With 131 synthetic recordings, the first recording-history open took about 1.58 seconds. The stack's `fittingSize` call took about 1.18 seconds, and discovery for 13 paths took about 100 ms. With 46 synthetic exports, the window took about 300–330 ms while the file visibility filter took about 0.2 ms. Synchronous row construction and AppKit layout dominate both paths. Use an isolated media profile when repeating the benchmark.

The history windows now present before validation starts. Background catalog checks and reusable table rows brought the first usable lists to about 59 ms and 82 ms on the same two sample sizes. The table created five recording cells and ten export cells on the first viewport. The recording check also verifies that an offscreen item gains media metadata only after scrolling to it.

### Metadata

- Source: Section timings from temporary builds of the recording and export history windows
- Related Files: [recording history](../src-tauri/native/LibraryWindow.swift), [export history](../src-tauri/native/ExportHistory.swift)
- Pattern-Key: kap2-history-first-layout-blocking

## [LRN-20261204-038] knowledge_gap

**Logged**: 2026-12-04
**Priority**: medium
**Status**: active
**Area**: AppKit history table layout

### Summary

Reserve a gap within the history rows when an overlay scroller shares their scroll view.

### Details

On macOS 26.5.2, a 640-point scroll view kept its full clip width with a 17-point overlay scroller starting at x=623. The legacy style ended the clip at x=623. With the overlay style, adding a 23-point trailing content inset shifted both the fitted table column and the scroller left by 23 points.

### Suggested Action

Keep the scroll view at its full width and reserve trailing space within each row's card for the overlay scroller and a small gap. Keep that space reserved while the scroller is transparent. The legacy layout already makes room for the scroller.

### Metadata

- Source: AppKit layout probe and recording and export history review
- Related Files: [shared history table](../src-tauri/native/HistoryNavigation.swift)
- Pattern-Key: kap2-history-overlay-scroller-gap
