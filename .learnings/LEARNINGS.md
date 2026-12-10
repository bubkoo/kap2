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
- Related Files: [ExportService](../src-tauri/native/Export/ExportService.swift), [export completion tests](../src-tauri/tests/ExportServiceTests.swift)
- Pattern-Key: kap2-export-publication-cancellation

### Context Maintenance

- Scope: Kap2 desktop disk and plugin export
- Authority: Native regression against a published MP4 and an asynchronous delivery callback
- Revalidation: Rerun both regressions after changing the writer, delivery, or export job state
- Validation: verified
- Last-Validated: 2026-12-03
- Evidence: [ExportServiceTests.swift](../src-tauri/tests/ExportServiceTests.swift)

### Resolution

ExportService preserves the successful disk result after publication and checks cancellation across share delivery.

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
- Related Files: [macOS workflow](../.github/workflows/macos.yml), [permission preflight](../src-tauri/native/Recording/PermissionHelpPanel.swift)
- Pattern-Key: kap2-adhoc-parallel-screen-permission

### Context Maintenance

- Scope: Side-by-side Kap2 ad hoc builds on macOS 26.5.2
- Authority: Signing requirements, per-process system log, and packaged app permission result
- Revalidation: Check the next test bundle after re-signing or changing its identity
- Validation: verified
- Last-Validated: 2026-12-03
- Evidence: [permission preflight](../src-tauri/native/Recording/PermissionHelpPanel.swift)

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
- Related Files: [screen writer](../src-tauri/native/Recording/ScreenRecordingWriter.swift), [native regression](../src-tauri/tests/ScreenRecordingWriterTests.swift)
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
- Related Files: [recording selection](../src-tauri/native/Recording/RegionPicker.swift), [geometry tests](../src-tauri/tests/RecordingSelectionOverlayTests.swift)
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
- Related Files: [recorder](../src-tauri/native/Recording/Recorder.swift), [region picker](../src-tauri/native/Recording/RegionPicker.swift)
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
- Related Files: [window flow verifier](../scripts/verify-window-flow.swift), [recorder](../src-tauri/native/Recording/Recorder.swift)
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
- Related Files: [capture target](../src-tauri/native/Recording/CaptureTarget.swift), [window picker](../src-tauri/native/Recording/WindowPicker.swift), [screen writer](../src-tauri/native/Recording/ScreenRecordingWriter.swift)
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
- Related Files: [editor](../src-tauri/native/Editing/Editor.swift), [export history](../src-tauri/native/History/ExportHistory.swift)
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
- Related Files: [result view](../src-tauri/native/Export/ExportResultView.swift), [editor](../src-tauri/native/Editing/Editor.swift), [layout tests](../src-tauri/tests/ExportResultLayoutTests.swift)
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
- Related Files: [desktop regression](../scripts/verify-window-flow.swift), [reopen handler](../src-tauri/native/Desktop/WindowPresentation.swift)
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
- Related Files: [GIF export](../src-tauri/native/Export/VideoExport.swift), [media regression](../scripts/verify-export.swift)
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
- Related Files: [region picker](../src-tauri/native/Recording/RegionPicker.swift), [upstream validation](../docs/upstream-validation.md)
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
- Related Files: [upstream validation](../docs/upstream-validation.md), [region picker](../src-tauri/native/Recording/RegionPicker.swift)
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
- Related Files: [external tool runner](../src-tauri/native/Support/ExternalTool.swift), [native verification](../scripts/verify-native.py)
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
- Related Files: [editor](../src-tauri/native/Editing/Editor.swift), [upstream validation](../docs/upstream-validation.md)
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
- Related Files: [video export](../src-tauri/native/Export/VideoExport.swift), [native verification](../scripts/verify-native.py)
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
- Related Files: [editor timeline](../src-tauri/native/Editing/EditorTimeline.swift), [window verification](../scripts/verify-window-flow.swift)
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
- Related Files: [timeline projection](../src-tauri/native/Editing/TimelineEditing.swift), [filmstrip renderer](../src-tauri/native/Editing/EditorTimeline.swift), [frame cache](../src-tauri/native/Editing/TimelineFrames.swift)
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
- Related Files: [timeline view](../src-tauri/native/Editing/EditorTimeline.swift), [window flow regression](../scripts/verify-window-flow.swift)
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
- Related Files: [timeline view](../src-tauri/native/Editing/EditorTimeline.swift)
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
- Related Files: [settings store](../src-tauri/native/Preferences/SettingsStore.swift), [localization probe](../scripts/verify-localizations.py)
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

### Revalidation

When Agent Access is already enabled, a read-only `kap2 targets --json` request confirms Screen Recording access through the installed process. Record the exit status and discard window metadata. The preview and history update matched the verified executable, started a new process, and preserved both the version 2 settings document and the existing grant.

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
- Related Files: [action controls](../src-tauri/native/Desktop/ActionControls.swift), [editor timeline](../src-tauri/native/Editing/EditorTimeline.swift), [desktop regression](../scripts/verify-window-flow.swift)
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
- Related Files: [recording history](../src-tauri/native/History/RecordingLibrary.swift), [local signing](../scripts/local-signing.sh)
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
- Related Files: [timeline gestures](../src-tauri/native/Editing/EditorTimeline.swift), [editor playback](../src-tauri/native/Editing/Editor.swift), [desktop regression](../scripts/verify-window-flow.swift)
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
- Related Files: [editor controls](../src-tauri/native/Editing/Editor.swift), [timeline history](../src-tauri/native/Editing/EditorTimeline.swift), [desktop regression](../scripts/verify-window-flow.swift)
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
- Related Files: [timeline selection](../src-tauri/native/Editing/TimelineEditing.swift), [trim gestures](../src-tauri/native/Editing/EditorTimeline.swift), [window regression](../scripts/verify-window-flow.swift)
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
- Related Files: [countdown](../src-tauri/native/Recording/RecordingCountdown.swift), [overlay](../src-tauri/native/Recording/RegionPicker.swift), [recorder](../src-tauri/native/Recording/Recorder.swift)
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
- Related Files: [video preview](../src-tauri/native/Editing/VideoPreview.swift), [result layout](../src-tauri/native/Export/ExportResultView.swift)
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
- Related Files: [selection drawing](../src-tauri/native/Recording/RegionPicker.swift)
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
- Related Files: [Dock handling](../src-tauri/native/Desktop/DockQuit.swift), [window flow](../scripts/verify-window-flow.swift)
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
- Related Files: [recording history](../src-tauri/native/History/LibraryWindow.swift), [export history](../src-tauri/native/History/ExportHistory.swift)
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
- Related Files: [shared history table](../src-tauri/native/History/HistoryNavigation.swift)
- Pattern-Key: kap2-history-overlay-scroller-gap

## [LRN-20261204-040] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Native source discovery

### Summary

Keep the localization checker and standalone verifiers recursive when grouping Swift files by feature.

### Details

Cargo and SwiftPM already discovered nested Swift files. The top-level localization scan could miss a moved file and allow an unknown key to ship. The verifier now inserts a nested source into an isolated fixture and requires the checker to report that file and key. Standalone compilers resolve each named source through the native tree and report missing or ambiguous names.

### Metadata

- Source: Nested-source negative check and Apple Silicon native verification
- Related Files: [Localization checker](../scripts/localizations.mjs), [source lookup](../scripts/native_sources.py), [native regression](../scripts/verify-native.py)
- Pattern-Key: kap2-native-recursive-checks

## [LRN-20261204-041] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Local app packaging

### Summary

A SwiftPM module cache cannot be reused at a different worktree path.

### Details

Cloning the Cargo release cache into an isolated worktree let the Rust dependencies be reused. The Kap2Control build then reported that a precompiled header referred to the old worktree's module cache. Running `swift package --package-path src-tauri/control --scratch-path <cloned-control-build> clean` cleared the invalid artifacts from the cloned cache. The rebuilt and signed app passed both offline MCP handshakes.

### Metadata

- Source: Isolated Apple Silicon app packaging and packaged control verification
- Related Files: [Native build](../src-tauri/build.rs), [Local packager](../scripts/package-macos.sh)
- Pattern-Key: kap2-swiftpm-scratch-cache-path

## [LRN-20261204-042] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Export History row layout

### Summary

Align the action group and its buttons to the trailing edge of their AppKit stacks.

### Details

A real export history row left 92.5 points to the right of its actions. A trailing group alone still left room inside the nested stack, whose contents aligned to the leading edge. Both stacks now use trailing gravity. The shared history scroll view insets the clip view while keeping the scroller at the window edge. The desktop probe observed a 12-point card inset and an 18-point gap to the scroller for long and short names, resized windows, and reused rows.

### Metadata

- Source: Export History row frame assertions and the history scroller verification
- Related Files: [Export History window](../src-tauri/native/History/ExportHistoryWindow.swift), [History table](../src-tauri/native/History/HistoryNavigation.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-history-action-trailing-gravity

## [LRN-20261204-043] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Media preview appearance

### Summary

Resolve the shared preview background in the view's effective appearance when assigning a layer color.

### Details

AppKit's under-page background resolved to a much darker translucent gray in light appearance on the test Mac. A small blend of the system window and label colors produced opaque, neutral light and dark surfaces. A layer color captures the appearance at assignment, so the shared preview view updates it on effective appearance changes. The editor player layer and the export media view remain centered inside that surface. A later iteration samples a small representative frame and shares that sampling task with the export result. Group the colorful pixels before averaging so opposite colors do not cancel into a gray sample. Each view rebuilds the same tint against its effective appearance. Cancel an old view's observer when its source changes so a late result cannot tint a newer source.

### Metadata

- Source: AppKit color probe and shared preview implementation
- Related Files: [Preview backdrop](../src-tauri/native/Editing/VideoPreview.swift), [Export result](../src-tauri/native/Export/ExportResultView.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-preview-background-effective-appearance

## [LRN-20261204-044] knowledge_gap

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Export size estimates

### Summary

Validate export size estimates against clips with the same settings and different motion.

### Details

On the test Mac, AVFoundation's asynchronous estimator returned about 1.24 MB for both static and moving 4-second, 640 × 360, 30 FPS inputs using the highest-quality H.264 preset. Actual exports were about 3.9 KB and 978 KB. The HEVC preset returned about 1.26 MB for both, with actual exports of about 12 KB and 1.20 MB. Those results make the preset estimate unsuitable on its own for a content-sensitive size label. Under Swift 6, the callback form kept the export session in its owning actor for this probe.

Three evenly spaced one-second exports initially looked promising on an eight-second clip with continuous motion. H.264 and HEVC extrapolations were within 5% and 9% of their final sizes, respectively. On a mixed clip whose one-second burst fell outside the three samples, they underestimated by 94% and 92%. The current GIF estimator showed the same blind spot: it returned 2,576 bytes against an 80,575-byte export for the mixed GIF. A two-second GIF produced identical sizes when the estimator encoded every frame.

### Suggested Action

Use a complete trial export for short clips when it fits the background budget. For longer clips, detect changes before choosing representative samples and compare the resulting error with actual exports on distinct footage. Reuse a completed export only while the selected format, source identity, trim, size, frame rate, audio, and encoding options match.

### Resolution

Kap2 prepares GIF selections of up to three seconds with the final encoder and a three-second background budget. The editor shows the completed byte count beside the format picker and cancels the trial when its inputs change. Keep the private file for the lifetime of the matching trial and copy it into the regular export staging directory so quick save and Save As still obey the same atomic publication and collision rules. The native regression confirms the trial is published without encoding again, and changing FPS takes the regular encoding path.

### Metadata

- Source: local AVFoundation estimates and completed exports of synthetic static and moving media
- Related Files: [Export formats](../src-tauri/native/Export/VideoExport.swift), [Editor export controls](../src-tauri/native/Editing/Editor.swift)
- Pattern-Key: kap2-content-sensitive-export-size-estimates

## [LRN-20261204-045] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Editor toolbar layout

### Summary

Balance the toolbar's side groups and reflow navigation before the controls compress.

### Details

Use equally sized leading and trailing slots to center the editing controls at typical editor widths. Give that balance lower priority than a control's horizontal compression resistance. Measure all three groups at their fitting widths and move navigation to a separate trailing row when space runs out. The same semantic timecode color serves the range and the ruler in both appearances. The native window checks cover the wide arrangement, minimum width, and appearance changes.

The two band fills already distinguish the toolbar from the ruler. A playhead crosses both the ruler and changing thumbnail colors, so draw its marker and stem as one white shape with a fine dark outline. Align the stem to the window's backing scale. The desktop check samples the rendered marker, join, and stem in both appearances to catch a color change across the boundary.

### Metadata

- Source: Kap2 native timeline window regression
- Related Files: [Timeline toolbar](../src-tauri/native/Editing/EditorTimelineToolbar.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-centered-toolbar-narrow-reflow

## [LRN-20261204-046] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Local macOS packaging

### Summary

Check free disk space when `swiftc` reports an output-stream I/O failure during packaging.

### Details

The release build failed with `No space left on device` after the native suites had passed. The SwiftPM test build and the Cargo release build use different output directories. Running `xcrun swift package --package-path src-tauri clean` removed the regenerable test build while preserving Cargo's cached dependencies and the existing signed app. After clearing the task's temporary fixtures, the release build and packaged MCP smoke check passed.

### Metadata

- Source: local disk-space diagnosis, release rebuild, and packaged CLI verification
- Related Files: [Local package script](../scripts/package-macos.sh), [Native verifier](../scripts/verify-native.py)
- Pattern-Key: kap2-native-package-disk-space

## [LRN-20261204-047] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Editor and export previews

### Summary

Reuse one blurred source frame in both previews and keep trim-handle scrubbing separate from the playhead.

### Details

Extend frame edges before Gaussian blur and crop the result back to the frame extent. This keeps the preview matte filled at the perimeter. Share the finished image between windows and let each view apply its appearance shading. During handle drags, wait for the current precise player seek before reading the latest handle position and seeking again. On release, show the committed playhead and keep the player paused.

### Metadata

- Source: native preview and trim regression checks
- Related Files: [Video preview](../src-tauri/native/Editing/VideoPreview.swift), [Editor](../src-tauri/native/Editing/Editor.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-shared-preview-frame-and-serialized-trim-seeks

## [LRN-20261204-048] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Editor and export previews

### Summary

Use the dominant brightness of a screen recording as the base for its preview matte.

### Details

Sample the frame interior and average the middle half of the brightness distribution. A small icon or white text has little effect on a dark interface, and evenly split dark and light regions get an intermediate tone. Apply only a bounded tint from the average color and blend in the same blurred frame. The editor and completed export share the sample. The progress label uses an appearance-matched neutral surface until the media preview is shown.

The ruler pixel check compares the visible mark with its neighboring gutter. Color management can shift captured bitmap channels away from their original design values, even when the geometry is correct.

### Metadata

- Source: adaptive preview fixtures and native desktop bitmap checks
- Related Files: [Video preview](../src-tauri/native/Editing/VideoPreview.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-dominant-brightness-preview-matte

## [LRN-20261204-049] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Recording history

### Summary

Bind a history thumbnail and its matte as one cached preview.

### Details

Use the same representative-frame request as the editor. Derive the matte from the decoded poster in the existing viewport task and cache both under the source fingerprint. A reused cell then replaces or clears both layers together. The desktop regression starts with a portrait that exposes the side margins, scrolls to a different source, and checks that the next cell has its own matte.

### Metadata

- Source: fixed black thumbnail backgrounds and recording history viewport regression
- Related Files: [Recording history](../src-tauri/native/History/LibraryWindow.swift), [Video preview](../src-tauri/native/Editing/VideoPreview.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-history-thumbnail-and-matte-cache

## [LRN-20261204-050] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Preview backdrop design

### Summary

Review fixed matte presets against the same footage and test automatic selection independently.

### Details

Keep the preview sample and its aspect ratio fixed while switching presets, so changes in the matte are easy to judge. Calculate automatic matches from raster samples and check that small saturated details leave neutral recordings in the neutral group. When adding subtle grain, inspect both themes at full scale. The low bits of a linear congruential generator produced visible diagonal patterns in the tiled preview. A deterministic xorshift sequence removed that pattern.

### Metadata

- Source: Kap2 backdrop preset prototype and browser checks in both orientations
- Pattern-Key: kap2-fixed-matte-preset-review

## [LRN-20261204-051] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Recording backdrop presets

### Summary

Resolve a backdrop once per recording fingerprint and calibrate the matcher on decoded video.

### Details

The catalog accepts the first valid preset for the recording ID and fingerprint. An editor and a visible gallery card can finish asynchronous sampling in either order and receive the stored result. Moving the file retains the choice. Replacing its contents clears it. A pale green fixture matched correctly as an RGB bitmap but fell below the chroma cutoff after H.264 encoding and AVFoundation decoding. Verify muted colors on encoded fixtures in both orientations.

### Metadata

- Source: shared preset regression and AVFoundation decoding of sixteen MP4 fixtures
- Related Files: [Preset matcher](../src-tauri/native/Editing/PreviewBackdropPreset.swift), [Recording library](../src-tauri/native/History/RecordingLibrary.swift)
- Pattern-Key: kap2-persisted-preset-and-decoded-calibration

## [LRN-20261204-052] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Recording history gallery

### Summary

Replace the selection set when browsing a single-selection collection view programmatically.

### Details

AppKit's select-items method adds index paths. After a mouse click followed by keyboard selection, the gallery could show outlines on both items. Assigning a singleton selection set and scrolling separately keeps the card outline and the preview selection synchronized. The selected source remains a demand for the preview even when its card scrolls offscreen.

After a horizontal jump, the clip view moved before AppKit updated its visible item views. Use layout attributes intersecting the document viewport to decide which recordings need posters when the bounds notification arrives.

### Metadata

- Source: isolated recording history window and selection regression
- Related Files: [Recording gallery](../src-tauri/native/History/RecordingHistoryGallery.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-gallery-singleton-selection

## [LRN-20261204-053] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: AppKit split view sizing

### Summary

Seed the sidebar width when constructing a resizable split view.

### Details

A zero-width sidebar fell back to its minimum width, and a high holding priority kept a later divider move from changing it. Initializing the sidebar view with its intended width and putting its holding priority just above the preview's let the divider move while the preview took the extra space on window resize. When restoring a sidebar at a narrow window size, AppKit tried to expand the window to fit the old sidebar width. Restoring the saved window frame lets both panes adapt to the available width.

### Metadata

- Source: native split view sizing probe and Recording History desktop regression
- Related Files: [Recording History window](../src-tauri/native/History/LibraryWindow.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-split-view-sidebar-sizing

## [LRN-20261204-054] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Recording history cards

### Summary

Calculate the uniform card height from the width inside the scroll view's side insets.

### Details

HistoryScrollView centers its clip view between two scroller insets. HistoryTable subtracts both insets before calculating the row height from the thumbnail aspect ratio. The card can fill its row as the divider moves, and the table can continue to load posters for visible rows. Keep the filename as the card's accessibility label and display its metadata with the active preview.

### Metadata

- Source: card-only Recording History layout and divider resize regression
- Related Files: [History table](../src-tauri/native/History/HistoryNavigation.swift), [Recording card](../src-tauri/native/History/RecordingHistoryRow.swift)
- Pattern-Key: kap2-aspect-ratio-history-cards

## [LRN-20261204-055] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Recording history preview design

### Summary

Treat the preview and its metadata as one surface when the video already has a visible edge.

### Details

Recording History painted its preset on the player view and used the window surface under the metadata. A tall, saturated example exposes the two side mattes and the seam above the metadata at the same time. The shared backdrop renderer still draws a neutral gradient for a nil preset. A transparent history player lets the preview and metadata inherit one system window surface, with a one-pixel outline confined to the fitted video. The same centered native toolbar can host leading and trailing actions in a single row.

### Metadata

- Source: native light and dark window captures and the 610-point history window regression
- Related Files: [Recording History window](../src-tauri/native/History/LibraryWindow.swift), [Preview background](../src-tauri/native/Editing/VideoPreview.swift)
- Pattern-Key: kap2-history-single-preview-surface

## [LRN-20261204-056] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Preview backdrop mockups

### Summary

Use the production preset matcher and renderer when comparing backdrop layouts.

### Details

Run PreviewBackdropPreset.sample on the encoded mockup footage and render PreviewBackdrop into an offscreen bitmap. Call displayIfNeeded on its child layers before rendering so the exported bitmap includes the grain. Reuse that exact rendered asset in each layout and vary only its placement, clipping, and opacity. This exercises decisions based on the real gradient and texture and makes the comparisons repeatable across light and dark recordings.

### Metadata

- Source: native backdrop rendering and the Recording History layout comparison
- Related Files: [Preset matcher](../src-tauri/native/Editing/PreviewBackdropPreset.swift), [Backdrop renderer](../src-tauri/native/Editing/VideoPreview.swift)
- Pattern-Key: kap2-native-backdrop-mockups

## [LRN-20261204-057] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Recording history backdrop

### Summary

Mask the backdrop layer behind the preview, with its lower fade aligned to the metadata.

### Details

Recording History reuses the stored preset on a separate PreviewBackdrop below the player and footer. Nested horizontal and vertical alpha gradients preserve the native texture near the video and fade to the system window surface. Calculate the vertical stops from the footer's actual frame when the pane lays out. In a screenshot comparison, hide AVPlayerView controls on both sides so the transient control dimming cannot be mistaken for a backdrop covering the video.

### Metadata

- Source: native narrow-window history regression and light and dark screenshot comparison with the backdrop toggled
- Related Files: [Recording History window](../src-tauri/native/History/LibraryWindow.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-history-layered-backdrop-fade

## [LRN-20261204-058] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Recording history backdrop

### Summary

Bound the backdrop's brightness difference from the window surface before fading its edges.

### Details

A dark preset with a near-opaque middle can look like heavy horizontal bars around a wide video even when every outer edge fades smoothly. Resolve the semantic window color in the view's effective appearance and compare its grayscale value with the preset's base and glow colors. Cap the opacity using the largest difference so Ocean and Carbon become subtle on a light window while Fog retains more detail. Recompute on appearance changes and apply the result to the backdrop view behind the player.

### Metadata

- Source: native appearance switching, visible history selection, and same-frame before-and-after screenshots
- Related Files: [Recording History window](../src-tauri/native/History/LibraryWindow.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-history-backdrop-brightness-budget

## [LRN-20261204-059] knowledge_gap

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: Recording History keyboard shortcuts

### Summary

Handle preview Space commands in the window scope when thumbnails own keyboard focus.

### Details

AVPlayerView can play on Space with its own controls focused. The same ready, paused preview stayed paused when a thumbnail table received the real key-down event. NSTableView inherits NSControl, so a playback shortcut that excludes every NSControl also excludes the gallery. Dispatch the window shortcut before row shortcuts so a collapsed sidebar still allows playback. Consume key repeats for the window playback command and keep the normal activation behavior of focused buttons.

### Metadata

- Source: native Space event reproduced with a ready history video and verified with the thumbnail list focused and collapsed
- Related Files: [History shortcut dispatch](../src-tauri/native/History/HistoryNavigation.swift), [Recording History window](../src-tauri/native/History/LibraryWindow.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-history-space-window-scope

## [LRN-20261204-060] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: AppKit media cards

### Summary

Resolve text colors against the card's preset and keep the shadow outside its clip.

### Details

The shared backdrop can contain the player and metadata as one clipped card. Give the shadow its own layer and an explicit path so it follows the card frame without evaluating the playing video for shadow geometry. Apply the preset's light or dark appearance to the card. AppKit can resolve a semantic color to the current appearance when an alpha component is applied. A dynamic color provider keeps the metadata ink tied to the card's appearance. Native screenshot sampling found that the default secondary label was too faint on Fog even though the title remained legible.

### Metadata

- Source: native screenshot and footer contrast comparisons for Fog and Ocean in opposing window appearances
- Related Files: [Recording History window](../src-tauri/native/History/LibraryWindow.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-media-card-local-appearance

## [LRN-20261204-061] knowledge_gap

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: AppKit sidebar materials

### Summary

Use a system sidebar and expose the window background where the glass should pick up color.

### Details

On macOS 26.5.2, an isolated AppKit window using `NSSplitViewItem(sidebarWithViewController:)` drew the inset system sidebar. Its sidebar stayed neutral over the synthetic backdrop while the window had an opaque fill. With `isOpaque = false` and a clear window background, the same item picked up blue near the top and green near the bottom when moved across colored bands. Give the detail pane its own background and keep the navigation content transparent. AppKit scroll edge effects deal with scrolling under floating controls.

### Metadata

- Source: synthetic AppKit window position probe and Apple's WWDC25 AppKit design session
- Related Files: [Recording History split view](../src-tauri/native/History/LibraryWindow.swift)
- Pattern-Key: kap2-native-sidebar-background-compositing

## [LRN-20261204-062] knowledge_gap

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: AppKit and Tauri sidebars

### Summary

Use a unified toolbar for glass behind the window controls. Keep a content view attached while moving WebKit.

### Details

On macOS 26.5.2, a compact toolbar placed the traffic lights above the glass in both root and embedded split view controllers. The unified toolbar extended the same system sidebar under the traffic lights. The native sidebar can sit in the existing file drop controller.

Tao reads `window.contentView` while handling layout. Setting it to `nil` while moving the existing Wry view crashed the packaged app. A placeholder view kept the window valid until the split view took over. A source-list table with empty selection disabled can already have its first row selected when the delegate is installed. Publish that initial selection explicitly so the mounted web content immediately renders the correct section.

### Metadata

- Source: packaged Preferences launch and selection checks, AppKit toolbar variants over a synthetic backdrop
- Related Files: [Window title and sidebar material](../src-tauri/native/Desktop/WindowTitle.swift), [Preferences sidebar](../src-tauri/native/Preferences/PreferencesSidebar.swift)
- Pattern-Key: kap2-full-height-sidebar-with-webkit

## [LRN-20261204-063] knowledge_gap

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: AppKit glass sidebar edges

### Summary

Place a behind-window material underneath the whole split view to blur the sidebar gutters.

### Details

The native glass is inset from the window frame. With a clear window background, sharp details behind the window remain visible in the gaps around the glass. A root-level `NSVisualEffectView` using `.underWindowBackground` and `.behindWindow` blurs those gaps while the system sidebar still picks up color. Keep the material below the split view and the right pane opaque. A synthetic striped backdrop revealed the bug at both window edges and verified the fix in light and dark appearances.

### Metadata

- Source: installed and packaged window comparisons over a synthetic striped backdrop on macOS 26.5.2
- Related Files: [Window sidebar material](../src-tauri/native/Desktop/WindowTitle.swift), [Desktop checks](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-glass-sidebar-gutter-material

## [LRN-20261204-064] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: AppKit sidebar and detail composition

### Summary

Use the system window material across both panes and allow AppKit to supply the overlay safe area.

### Details

A backing material can pass a transparency test and still leave a visible break at the divider. On macOS 26.5.2, `.underWindowBackground` produced a gray rim beside an independently filled white detail pane. Sharing `.windowBackground` with `.followsWindowActiveState` removed that break in both key and inactive windows while retaining subtle backdrop tint. Enable `automaticallyAdjustsSafeAreaInsets` on the detail item and pin media and WebKit content to its usable area. WebKit's system `Canvas` matched the native surface in light and dark appearance. Extending a media card through `NSBackgroundExtensionView` pulled its dark content into the titlebar in the prototype.

### Metadata

- Source: AppKit composition variants and before/after screenshots from packaged Kap2 windows over the same backdrop
- Related Files: [Window chrome](../src-tauri/native/Desktop/WindowTitle.swift), [Recording History](../src-tauri/native/History/LibraryWindow.swift), [Preferences](../src-tauri/native/Preferences/PreferencesSidebar.swift)
- Pattern-Key: kap2-sidebar-shared-system-canvas

## [LRN-20261204-065] best_practice

**Logged**: 2026-12-04
**Priority**: medium
**Status**: resolved
**Area**: AppKit window outline and sidebar depth

### Summary

Use the standard opaque window background for the system outline and sidebar shadow.

### Details

On macOS 26.5.2, a clear window filled with a behind-window material drew a darker outermost strip than Finder even when the top and split backgrounds were continuous. Restoring the opaque semantic window background matched the sampled Finder outline in key and inactive states. Turning off `hasShadow` removed the rest of the window shadow as well. AppKit still drew the floating sidebar's focus-dependent projection and picked up backdrop tint with the standard window surface. Use the key and inactive captures of the same window to measure the sidebar shadow separately from the outline.

### Metadata

- Source: controlled Finder and packaged Kap2 screenshots with matched backdrop and focus states
- Related Files: [Window chrome](../src-tauri/native/Desktop/WindowTitle.swift), [Desktop verification](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-system-window-outline-and-sidebar-shadow

## [LRN-20261204-066] knowledge_gap

**Logged**: 2026-12-04
**Priority**: low
**Status**: resolved
**Area**: Preferences sidebar layout

### Summary

Account for scroll view content insets when aligning native rows with the web pane.

### Details

The unified toolbar's safe area started 66 points below the top of the window, while the first preferences card started at 60. Moving the scroll view to 60 left the first row at 66 because automatic content insets compensated for the offset. Disabling automatic insets for this sidebar makes the explicit position control the row itself. Packaged screenshots showed both top edges at pixel 120 in the normal and narrow window.

### Metadata

- Source: AppKit layout probe and packaged Preferences screenshots at two window widths
- Related Files: [Preferences sidebar](../src-tauri/native/Preferences/PreferencesSidebar.swift), [Preferences styles](../src/App.css)
- Pattern-Key: kap2-preferences-scroll-top-alignment

## [LRN-20261205-001] best_practice

**Logged**: 2026-12-05
**Priority**: medium
**Status**: resolved
**Area**: AppKit editor window chrome

### Summary

Use a visible unified toolbar to give a full-bleed editor the system toolbar window outline.

### Details

On macOS 26.5.2, the titlebar-only editor used smaller corners than the unified toolbar in Preferences and Recording History. A visible, empty `NSToolbar` with `.unified` gave all three windows the same outer shape. The editor's title and traffic lights can still follow pointer hover. Hiding the toolbar itself restores the smaller outline. Shadow-free window captures made it possible to compare the four alpha silhouettes directly.

### Metadata

- Source: packaged window captures and isolated AppKit toolbar variants
- Related Files: [Editor window](../src-tauri/native/Editing/Editor.swift), [Desktop verification](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-native-toolbar-window-corners

## [LRN-20261205-002] best_practice

**Logged**: 2026-12-05
**Priority**: medium
**Status**: resolved
**Area**: AppKit Recording History toolbar

### Summary

Place a sidebar toggle before the system tracking separator to anchor it beside the traffic lights.

### Details

With the native sidebar expanded, AppKit positions ordinary toolbar items in the detail pane. A leading toggle there moves with the sidebar divider and jumps when the sidebar closes. Inserting `.sidebarTrackingSeparator` after the toggle puts it in the sidebar portion of the toolbar. The same pointer position collapsed and restored the list in both the 960-point and 610-point packaged windows.

### Metadata

- Source: AppKit layout comparison, desktop regression, and pointer checks in the packaged app
- Related Files: [Window toolbar](../src-tauri/native/Desktop/WindowTitle.swift), [Recording History](../src-tauri/native/History/LibraryWindow.swift)
- Pattern-Key: kap2-anchor-sidebar-toolbar-item

## [LRN-20261205-003] best_practice

**Logged**: 2026-12-05
**Priority**: medium
**Status**: resolved
**Area**: AppKit area preset menus

### Summary

Use a right-aligned tab stop in a native menu title for a secondary ratio column.

### Details

`NSMenuItemBadge` displays trailing text in a capsule on macOS 26.5.2. An attributed title with a measured right-aligned tab and semantic secondary label color displays a plain ratio column. AppKit draws the checkmark and adjusts both text colors when a row is highlighted. An `NSPopUpButtonCell` with `usesItemFromMenu` disabled needs an explicit `menuItem` to display a compact title. Changing the selected menu item and restoring a recent area both update this display item.

### Metadata

- Source: native menu appearance probes and mouse and keyboard checks against the production region picker
- Related Files: [Area controls](../src-tauri/native/Recording/RegionPicker.swift), [Desktop verification](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-native-menu-ratio-column

## [LRN-20261205-004] knowledge_gap

**Logged**: 2026-12-05
**Priority**: medium
**Status**: resolved
**Area**: AppKit toolbar control hover

### Summary

Track hover using the toolbar button's actual hit rectangle.

### Details

The title bar reported a visible rectangle much larger than the sidebar button's bounds. Tracking with `.inVisibleRect` left the packaged button at its idle appearance when the pointer moved over it. Using `cursorHitRect` for an explicit tracking rectangle and updating hover on pointer motion produced the circular highlight and stronger icon tint. A screenshot pair taken at the same window position verified both changes.

### Metadata

- Source: native toolbar layout probe, packaged window screenshot comparison, and expanded/collapsed pointer checks
- Related Files: [Sidebar button](../src-tauri/native/History/LibraryWindow.swift), [Hit rectangle](../src-tauri/native/Desktop/ActionControls.swift)
- Pattern-Key: kap2-sidebar-hover-hit-rectangle

## [LRN-20261205-005] best_practice

**Logged**: 2026-12-05
**Priority**: medium
**Status**: resolved
**Area**: AppKit sidebar scroll edge

### Summary

Extend the sidebar scroll view beneath the system toolbar to activate its native soft edge.

### Details

Pinning the list to the sidebar's safe area clipped thumbnails at a hard horizontal line. Extending the scroll view to the sidebar's top lets AppKit fade and blur the scrolling thumbnails beneath the toolbar. The automatic content inset incorporates `NSView.additionalSafeAreaInsets`, so the same six-point spacing applies to the first card at rest. Pin the empty-state message to the safe area. In the packaged app, the same colorful test thumbnail faded into the control area during scrolling and returned to its previous position at the top.

### Metadata

- Source: AppKit layout variants, packaged scroll captures, and desktop window verification
- Related Files: [Recording History](../src-tauri/native/History/LibraryWindow.swift), [History list](../src-tauri/native/History/HistoryNavigation.swift)
- Pattern-Key: kap2-sidebar-native-scroll-edge

## [LRN-20261205-006] best_practice

**Logged**: 2026-12-05
**Priority**: medium
**Status**: resolved
**Area**: AppKit sidebar titlebar material

### Summary

Add a masked titlebar material inside the sidebar safe-area inset to soften bright thumbnail colors.

### Details

The native scroll edge can still let saturated thumbnail colors show strongly behind the window controls. A `.titlebar` visual effect with `.withinWindow` blending and a downward fade reduces the color there. The lower edge follows the top safe-area guide so the first thumbnail starts below the extra material at rest. The overlay returns `nil` from `hitTest` so the original scroll and button events reach their controls. Packaged captures over the same colorful fixture verified the stronger material and the original first-card position.

### Metadata

- Source: light and dark AppKit material probes, packaged captures, and desktop window verification
- Related Files: [Recording History](../src-tauri/native/History/LibraryWindow.swift)
- Pattern-Key: kap2-titlebar-material-over-native-scroll-edge

## [LRN-20261205-007] knowledge_gap

**Logged**: 2026-12-05
**Priority**: low
**Status**: resolved
**Area**: Editor pointer tracking

### Summary

Convert pointer positions into the preview's hit rectangle for titlebar hover.

### Details

Computing the hover boundary from the height of the bottom export bar included the playback controls and timeline. Store the actual preview view and convert each window event to its visible hit rectangle. This follows the preview as the layout changes. Packaged pointer checks verified that entering the preview reveals the titlebar and that moving over playback controls, the timeline, or export controls hides it.

### Metadata

- Source: native window regression and packaged hover screenshots
- Related Files: [Editor window](../src-tauri/native/Editing/Editor.swift), [Desktop verification](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-editor-preview-hit-rectangle-for-titlebar

## [LRN-20261205-008] best_practice

**Logged**: 2026-12-05
**Priority**: medium
**Status**: resolved
**Area**: AppKit editor titlebar layout

### Summary

Update the hover titlebar height in `updateConstraints()` before AppKit lays out the band and label.

### Details

Changing the constraint in the root view's `layout()` left the band at 32 pt even though its height constraint was 52 pt. The label moved 20 pt above the traffic lights. Moving the calculation to `updateConstraints()` let AppKit apply the new geometry to the band and label together. Check the first hover before changing the timeline layout, since a later layout pass can mask the mismatch.

### Metadata

- Source: AppKit layout reproduction and editor window regression
- Related Files: [Editor window](../src-tauri/native/Editing/Editor.swift), [Desktop verification](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-editor-titlebar-height-update-constraints

## [LRN-20261205-009] best_practice

**Logged**: 2026-12-05
**Priority**: medium
**Status**: resolved
**Area**: Recording backdrop compatibility

### Summary

Resolve retired preset IDs at the shared catalog lookup.

### Details

A legacy dark ID can resolve to a current light preset before the editor or history requests a representative frame. The catalog keeps the source fingerprint and saved edits intact, while all preview surfaces immediately receive the same current preset. New matches write a current ID. A pale green H.264 sample decoded to a 16-level RGB channel spread on macOS, so the matcher accepts that tint while still requiring a dominant hue across the sample.

### Metadata

- Source: legacy catalog checks and sixteen decoded H.264 samples in both orientations
- Related Files: [Preset matcher](../src-tauri/native/Editing/PreviewBackdropPreset.swift), [Recording library](../src-tauri/native/History/RecordingLibrary.swift)
- Pattern-Key: kap2-retired-preset-ids-resolve-at-catalog-read

## [LRN-20261205-010] best_practice

**Logged**: 2026-12-05
**Priority**: medium
**Status**: resolved
**Area**: Native preview surfaces

### Summary

Let the window supply the preview background and align the outline to the fitted video.

### Details

A transparent stage and metadata area share the window's semantic background as its appearance changes. Draw the outline at the fitted video bounds and derive its width from the backing scale. In desktop checks, allow half a physical pixel when comparing fitted bounds. Aspect-fit arithmetic returned a height of `249.00000000000003` pt in a 249 pt stage and failed an exact `CGRect.contains` check despite correct rendering.

### Metadata

- Source: native window checks and a portrait export in both appearances
- Related Files: [Video preview](../src-tauri/native/Editing/VideoPreview.swift), [Desktop verification](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-preview-window-background-and-pixel-tolerance

## [LRN-20261205-011] best_practice

**Logged**: 2026-12-05
**Priority**: medium
**Status**: resolved
**Area**: AppKit sidebar scrollers

### Summary

Measure the knob separately from the scroller frame when matching a sidebar scrollbar.

### Details

On macOS 26.5.2, `NSScroller.scrollerWidth(for:scrollerStyle:)` reports a 15 pt frame for a small overlay scroller, while `rect(for: .knob)` reports a 4 pt unexpanded knob. The regular overlay knob measures 6 pt. Set the vertical scroller's control size and let AppKit choose the style from the user's scroll bar preferences. Keeping card insets independent of the knob size avoids resizing the thumbnail grid.

### Metadata

- Source: Finder sidebar comparison and AppKit overlay and legacy width probe
- Related Files: [History table](../src-tauri/native/History/HistoryNavigation.swift), [Recording History](../src-tauri/native/History/LibraryWindow.swift)
- Pattern-Key: kap2-sidebar-scroller-frame-versus-knob

## [LRN-20261205-012] best_practice

**Logged**: 2026-12-05
**Priority**: medium
**Status**: resolved
**Area**: Recording History preview layout

### Summary

Align the preview area with the first thumbnail's resting top edge and center the fitted video within it.

### Details

An 8 pt table intercell spacing puts the first thumbnail 4 pt below the scroll content's top. Share the 10 pt content inset across the two panes and subtract that 4 pt when positioning the sidebar's scroll content. Use window coordinates to compare the preview area's top with the first thumbnail at rest. Check the media midpoint separately so wide or small clips use equal margins. Portrait, landscape, and 320 by 180 playback verified both constraints at two window widths. Scrolling the sidebar leaves the preview area pinned.

### Metadata

- Source: Recording History window geometry and playback checks on macOS 26.5.2
- Related Files: [Recording History](../src-tauri/native/History/LibraryWindow.swift), [Desktop verification](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-align-history-preview-to-resting-thumbnail

## [LRN-20261207-001] best_practice

**Logged**: 2026-12-07
**Priority**: medium
**Status**: resolved
**Area**: Kap2 worktree cleanup

### Summary

Verify committed files and save unique build artifacts before reclaiming checkout caches.

### Details

A nearly full volume prevented Codex from creating the thread writer lock needed for handoff. After comparing committed blobs with the original worktrees and verifying a Git bundle, move local installer backups and signed bundles to the recovery directory. Removing only regenerable Rust and Swift build caches restored enough space for the handoff to report its actual remaining blocker, a pending composer draft. A fast-forward can bring the complete version to the primary checkout while the originating chat still has its own checkout binding.

### Metadata

- Source: Git blob verification, a recoverable Git bundle, and Codex archive and handoff results
- Pattern-Key: kap2-worktree-cleanup-recoverability-and-writer-lock

## [LRN-20261208-001] knowledge_gap

**Logged:** 2026-12-08
**Priority:** medium
**Status:** resolved
**Area:** screen recording startup

### Summary

Keep the transparent selection window available when preparing a full-screen capture.

### Details

On macOS 26.5.2, an accessory app with only an NSStatusItem was absent from ScreenCaptureKit's on-screen application inventory. Ordering a clear, click-through window with hidden content made the app and window available. After removing the floating stop button, the full-screen picker reuses its selection window with the drawing view hidden. The display capture filter can still exclude Kap2 by process ID.

### Suggested Action

When changing the lifetime of recording surfaces, verify that ScreenCaptureKit lists the retained window after the picker closes. The desktop regression checks this inventory when screen recording permission is available.

### Metadata

- Source: Isolated ScreenCaptureKit inventory probe and authorized desktop regression on macOS 26.5.2
- Related Files: [RegionPicker](../src-tauri/native/Recording/RegionPicker.swift), [RecordingService](../src-tauri/native/Recording/RecordingService.swift), [Desktop verification](../scripts/verify-window-flow.swift)
- Pattern-Key: kap2-display-capture-self-exclusion-window
