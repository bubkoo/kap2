import AppKit
import AVFoundation
import AVKit

private struct ForegroundInterruption: LocalizedError {
    let operation: String
    let application: String

    var errorDescription: String? { "\(operation) Desktop focus moved to \(application)." }
}

@MainActor
private final class WindowFlowCheck: NSObject, NSApplicationDelegate {
    private let fixture: URL
    private let previousApp = NSWorkspace.shared.frontmostApplication
    private var reopenCount = 0
    private var reopenedWhileActive = false
    private var resignedActive = false
    private weak var expectedMinimizedEditor: NSWindow?
    private var sawMinimizedReopen = false

    init(fixture: URL) {
        self.fixture = fixture
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await verify()
                finish(0)
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                finish(error is ForegroundInterruption ? EX_TEMPFAIL : EXIT_FAILURE)
            }
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        resignedActive = true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        let checkingMinimizedEditor = expectedMinimizedEditor?.isMiniaturized == true
        if checkingMinimizedEditor { sawMinimizedReopen = hasVisibleWindows }
        reopenedWhileActive = sender.isActive
        kap2Reopen(hasVisibleWindows)
        reopenCount += 1
        // Suppress AppKit's default restore for the minimized-editor check.
        return hasVisibleWindows && !checkingMinimizedEditor
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.map({ $0.resolvingSymlinksInPath() }) == [fixture],
              let data = try? JSONEncoder().encode([fixture.path]) else { return }
        // The desktop file-open event queues the native call on the main thread.
        DispatchQueue.main.async {
            String(decoding: data, as: UTF8.self).withCString(kap2ImportRecordings)
        }
    }

    private var captureWindowVisible: Bool {
        recorderToolbarVisible || permissionGuideVisible
    }

    private var recorderToolbarVisible: Bool {
        NSApp.windows.contains { $0.isVisible && $0.title == L10n.text("recording.toolbar") }
    }

    private var permissionGuideVisible: Bool {
        NSApp.windows.contains { $0.isVisible && $0 is PermissionHelpPanel }
    }

    private var editor: NSWindow? {
        NSApp.windows.first { $0.title == fixture.lastPathComponent && $0.isVisible }
    }

    private func verify() async throws {
        try require(!NSApp.isActive, "The window check must start in the background.")
        try verifySettingsMigration()
        try await reopen(background: true)
        try require(!NSApp.isActive && !captureWindowVisible && Recorder.shared.canStartAutomation,
                    "A background reopen started the capture interface.")
        print("PASS background reopen keeps the capture windows closed")

        let screenAccess = RecordingPermission.screen.isGranted
        try await reopen()
        try await waitFor("A foreground reopen did not show a capture window.", requiresFocus: true) { self.captureWindowVisible }
        if screenAccess {
            try require(recorderToolbarVisible && !permissionGuideVisible,
                        "A foreground reopen with screen recording permission should show the recording toolbar.")
            print("PASS foreground reopen shows the recording toolbar with screen recording permission")
        } else {
            try require(permissionGuideVisible && !recorderToolbarVisible,
                        "A foreground reopen without screen recording permission should show the permission guide.")
            print("PASS foreground reopen shows the permission guide when screen recording requires authorization")
        }

        try open([fixture.path])
        try await waitFor("Opening the fixture did not show the editor.") { self.editor != nil }
        try await waitFor("Opening a valid video left a capture window visible.") { !self.captureWindowVisible }
        guard let openedEditor = editor else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The editor closed before the reopen check.",
            ])
        }
        print("PASS opening a video dismisses the capture window and shows the editor")
        try await verifyTimeline(in: openedEditor)

        try await reopen()
        try require(editor === openedEditor && !captureWindowVisible,
                    "Reopening over the visible editor changed the active window flow.")
        print("PASS reopening over the editor keeps the editor open")

        try await verifyMinimizedEditor(openedEditor)
        try await verifyIndependentResults(from: openedEditor)
        try await verifyHistoryViewport()
        try await verifyAreaPointers()
        try await verifyPendingWindowRestore()
        try await verifyDismissedWindowRestore()
        try verifyCrosshair()
    }

    private func verifyIndependentResults(from first: NSWindow) async throws {
        let directory = fixture.deletingLastPathComponent().appending(path: "quick-exports", directoryHint: .isDirectory)
        let secondSource = fixture.deletingLastPathComponent().appending(path: "another.mp4")
        let settings = SettingsStore.shared
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: fixture, to: secondSource)
        try settings.update { $0.exportFolderPath = directory.path }
        Recorder.shared.openOriginal(secondSource)
        guard let second = NSApp.windows.first(where: { $0.title == secondSource.lastPathComponent }), let root = second.contentView,
              let timeline = timeline(in: root) else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "The second editor did not open."])
        }
        try await waitFor("The second editor did not take focus.", requiresFocus: true) { second.isKeyWindow }
        try await waitFor("The second editor did not load.") { timeline.selection.duration > 6 }
        try require(first.isVisible && second.isVisible, "Opening another video replaced the original editor.")

        try await verifyEditingKeys(in: second, root: root, timeline: timeline)
        let baseName = "another-edited.mp4"
        let firstOutput = directory.appending(path: baseName)
        try require(second.performKeyEquivalent(with: key("\r", in: second, flags: .command)), "Command-Return did not start conversion.")
        try require(second.attachedSheet == nil, "Quick save opened a save dialog in a valid default folder.")
        try await waitFor("Quick save did not publish the first file.") {
            ExportHistory.shared.entries.contains { $0.output == firstOutput && $0.status == .completed }
        }
        guard let firstResult = NSApp.windows.first(where: { $0.title == baseName && $0.isVisible }),
              let playerView = firstResult.contentView.flatMap({ descendant(AVPlayerView.self, in: $0) }) else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "The first conversion result did not open."])
        }
        try require(firstResult.frame.width > firstResult.frame.height && playerView.superview?.layer?.backgroundColor == nil,
                    "The result lost its landscape shape or painted a contrasting video background.")
        try await waitFor("The result preview did not load its output.") { playerView.player != nil }
        try await waitFor("The conversion result did not start playing in the key window.", requiresFocus: true) {
            firstResult.isKeyWindow && (playerView.player?.rate ?? 0) != 0
        }
        firstResult.makeFirstResponder(nil)
        firstResult.sendEvent(try key(" ", in: firstResult))
        try require(playerView.player?.rate == 0, "Space did not pause the conversion result.")
        firstResult.sendEvent(try key("\u{1b}", in: firstResult))
        try await waitFor("Returning to editing did not focus the source.", requiresFocus: true) { second.isKeyWindow }

        let nextOutput = directory.appending(path: "another-edited 2.mp4")
        let originalBytes = try Data(contentsOf: firstOutput)
        try require(second.performKeyEquivalent(with: key("\r", in: second, flags: .command)), "A second quick save did not start.")
        try await waitFor("The second quick save did not publish its numbered file and window.") {
            ExportHistory.shared.entries.contains { $0.output == nextOutput && $0.status == .completed }
                && NSApp.windows.contains { $0.title == nextOutput.lastPathComponent && $0.isVisible }
        }
        let savedBytes = try Data(contentsOf: firstOutput)
        try require(firstResult.isVisible && first.isVisible && second.isVisible && originalBytes == savedBytes,
                    "The next conversion replaced a window or a pre-existing export.")
        let duration = try await AVURLAsset(url: nextOutput).load(.duration).seconds
        try require(duration.isFinite && duration > 0, "The numbered MP4 is unreadable.")
        print("PASS conversion opens independent results, quick saves twice, and preserves the previous file and editors")

        second.makeKeyAndOrderFront(nil)
        try await verifySavePanel(in: second, modifiers: [.command, .shift])
        try settings.update { $0.exportFolderPath = directory.appending(path: "missing").path }
        try await verifySavePanel(in: second, modifiers: .command)
        print("PASS Save As and an unavailable quick-save directory use the native file chooser")

        second.makeKeyAndOrderFront(nil)
        try await waitFor("The second editor could not take focus before closing.", requiresFocus: true) { second.isKeyWindow }
        DockQuit.closeCurrentWindow()
        try await waitFor("Close Current Window did not close the second editor.") { !second.isVisible }
        try require(first.isVisible && firstResult.isVisible, "Closing the front editor closed another window.")
        try await verifyHistorySelection()
        for window in NSApp.windows where window.isVisible && window.canBecomeMain { window.close() }
        print("PASS closing the current editor keeps other editors and conversion results open")
    }

    private func verifyEditingKeys(in window: NSWindow, root: NSView, timeline: EditorTimeline) async throws {
        timeline.mouseDown(with: try mouse(.leftMouseDown, at: 3, xOffset: 0, in: timeline))
        timeline.mouseUp(with: try mouse(.leftMouseUp, at: 3, xOffset: 0, in: timeline))
        let originalEnd = timeline.end
        window.sendEvent(try key("]", in: window))
        try require(abs(timeline.end - 3) < 0.01, "The right-trim shortcut did not use the playhead.")
        timeline.undoTrim()
        window.sendEvent(try key("[", in: window))
        try require(abs(timeline.start - 3) < 0.01, "The left-trim shortcut did not use the playhead.")
        timeline.undoTrim()
        guard let field = descendant(NSTextField.self, in: root, where: { $0.isEditable }) else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "No editor input to check shortcut focus."])
        }
        try require(window.makeFirstResponder(field), "The editor input did not accept focus.")
        window.sendEvent(try key("]", in: window))
        try require(window.hasShortcutTextInput && timeline.end == originalEnd, "A trim shortcut ran while editing a field.")
        window.makeFirstResponder(nil)
        print("PASS trim shortcuts act at the playhead and respect text input focus")
    }

    private func verifySavePanel(in window: NSWindow, modifiers: NSEvent.ModifierFlags) async throws {
        try await waitFor("The editor did not regain focus before opening a save dialog.", requiresFocus: true) { window.isKeyWindow }
        try require(window.performKeyEquivalent(with: key("\r", in: window, flags: modifiers)), "The export key equivalent was not handled.")
        try await waitFor("The save dialog did not attach to the editor.") { window.attachedSheet != nil }
        if let panel = window.attachedSheet as? NSSavePanel { panel.cancel(nil) }
        else if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
        try await waitFor("The save dialog did not close.") { window.attachedSheet == nil }
    }

    private func verifyHistorySelection() async throws {
        var opened: URL?
        let history = LibraryWindow { opened = $0 }
        history.present()
        guard let window = history.window as? HistoryNavigationWindow, let view = window.contentView else {
            try require(false, "Recording History did not install a keyboard handler.")
            return
        }
        try await waitFor("History did not load a row.") { self.descendant(HistoryRow.self, in: view) != nil }
        try require(window.handleShortcut(key(DesktopShortcut.down.key, in: window)), "History did not handle Arrow Down.")
        guard let row = descendant(HistoryRow.self, in: view, where: { $0.isSelected }) else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "Arrow Down did not highlight a history row."])
        }
        let expected = try RecordingLibrary.shared.sourceURL(row.entryID)
        try require(window.handleShortcut(key("\r", in: window)), "History did not handle Return.")
        try await waitFor("Return did not edit the highlighted recording.") { opened == expected }
        window.close()
        print("PASS history arrows highlight a row and Return edits exactly that recording")
    }

    private func verifyHistoryViewport() async throws {
        struct Catalog: Encodable {
            let version = 1
            var entries: [RecordingEntry]
        }

        let dir = fixture.deletingLastPathComponent().appending(path: "history-viewport", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        let count = 48
        let fingerprint = try RecordingEntry.Fingerprint(fixture)
        var catalog = Catalog(entries: [])
        var exports: [ExportHistory.Entry] = []
        for index in 0...count {
            let source = dir.appending(path: "recording-\(index).mp4")
            if index < count { try files.linkItem(at: fixture, to: source) }
            let date = Date(timeIntervalSinceReferenceDate: Double(index))
            catalog.entries.append(RecordingEntry(id: UUID(), path: source.path, addedAt: date, recordedAt: date, fingerprint: fingerprint))
            exports.append(ExportHistory.Entry(id: UUID(), source: fixture, output: source, format: .mp4, date: date, status: .completed))
        }
        let recordingsFile = dir.appending(path: "recordings.json")
        let exportsFile = dir.appending(path: "exports.json")
        try JSONEncoder().encode(catalog).write(to: recordingsFile)
        try JSONEncoder().encode(exports.reversed()).write(to: exportsFile)
        let library = RecordingLibrary(file: recordingsFile)
        let exportHistory = ExportHistory(file: exportsFile)

        let recordingWindow = LibraryWindow(library: library) { _ in }
        recordingWindow.present()
        defer { recordingWindow.close() }
        guard let window = recordingWindow.window, let root = window.contentView,
              let recording = descendant(NSTableView.self, in: root) else {
            try require(false, "Recording History did not install its table.")
            return
        }
        try require(window.isVisible && recording.numberOfRows == 0, "Recording History waited for file checks before showing its window.")
        try await waitFor("Recording History did not filter the missing file.") { recording.numberOfRows == count }
        let first = catalog.entries[count - 1].id
        let last = catalog.entries[0].id
        func duration(_ id: UUID) -> Double? { library.recordings.first { $0.id == id }?.duration }
        try await waitFor("The first visible recording did not load a preview.") { duration(first) != nil }
        try require(recording.view(atColumn: 0, row: count - 1, makeIfNecessary: false) == nil && duration(last) == nil,
                    "An offscreen recording created a cell or loaded media before it was visible.")
        recording.scrollRowToVisible(count - 1)
        try await waitFor("Scrolling did not load the newly visible recording.") { duration(last) != nil }
        try require(duration(catalog.entries[count / 2].id) == nil, "Scrolling eagerly loaded recordings outside the viewport.")

        let exportWindow = ExportHistoryWindow(history: exportHistory)
        exportWindow.present()
        defer { exportWindow.close() }
        guard let window = exportWindow.window, let root = window.contentView,
              let export = descendant(NSTableView.self, in: root) else {
            try require(false, "Export History did not install its table.")
            return
        }
        try require(window.isVisible && export.numberOfRows == 0, "Export History waited for file checks before showing its window.")
        try await waitFor("Export History did not filter the missing file.") { export.numberOfRows == count }
        try require(export.view(atColumn: 0, row: count - 1, makeIfNecessary: false) == nil,
                    "Export History created an offscreen cell.")
        export.scrollRowToVisible(count - 1)
        try await waitFor("The offscreen export did not render after scrolling.") {
            (export.view(atColumn: 0, row: count - 1, makeIfNecessary: false) as? HistoryRow)?.entryID == exports[0].id
        }
        let pending = UUID()
        let pendingFile = dir.appending(path: "pending.mp4")
        exportHistory.begin(pending, source: fixture, output: pendingFile, format: .mp4, cancel: {})
        try await waitFor("An in-progress export was hidden before creating its file.") { export.numberOfRows == count + 1 }
        exportHistory.finish(pending, status: .canceled)
        try await waitFor("The canceled export with no result was not removed.") { export.numberOfRows == count }
        print("PASS both histories show before file validation, render visible rows, and load recording previews on scroll")
    }

    private func verifySettingsMigration() throws {
        let defaults = UserDefaults.standard
        defaults.set(60, forKey: "captureFPS")
        defaults.set(false, forKey: "shortcutsEnabled")
        defaults.set(false, forKey: "showCursor")
        let options = AppOptions.shared
        options.initialize()
        try require(options.captureFPS == 60 && !options.showCursor && !options.shortcutsEnabled,
                    "The desktop did not use the imported settings.")
        #"{ "field": "showCursor", "boolean": true }"#.withCString(kap2UpdateAppOption)
        let file = URL.applicationSupportDirectory.appending(path: "Kap2/settings.json")
        let saved = try SettingsSchema.decode(Data(contentsOf: file))
        try require(saved.settings.showCursor && saved.settings.captureFPS == 60,
                    "The desktop did not update the versioned settings after migration.")
        #"{ "field":"pauseShortcut", "shortcut":{"code":"KeyP","option":true,"shift":true,"control":false,"command":false} }"#
            .withCString(kap2UpdateAppOption)
        try require(SettingsStore.shared.current.pauseShortcut == RecordingShortcut(code: "KeyP", option: true, shift: true),
                    "The independent pause shortcut was not saved.")
        #"{ "field":"pauseShortcut", "shortcut":{"code":"KeyO","option":false,"shift":false,"control":false,"command":true} }"#
            .withCString(kap2UpdateAppOption)
        try require(SettingsStore.shared.current.pauseShortcut?.code == "KeyP",
                    "A global pause shortcut was allowed to replace Open Video.")
        #"{ "field":"pauseShortcut", "boolean":false }"#.withCString(kap2UpdateAppOption)
        try require(SettingsStore.shared.current.pauseShortcut == nil, "The pause shortcut could not be cleared.")
        print("PASS desktop startup imports legacy settings and preference changes write the versioned file")
        print("PASS the optional global pause shortcut can be saved and cleared, and protects existing commands")
    }

    private func verifyTimeline(in window: NSWindow) async throws {
        guard let root = window.contentView, let timeline = timeline(in: root) else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The editor did not install a filmstrip."
            ])
        }
        try await waitFor("The editor did not load the source duration.") { timeline.selection.duration > 6 }
        try await verifyClickToSeek(in: root, timeline: timeline)
        try verifyTimelinePointers(timeline)
        try await verifyFilmstripZoom(timeline)
        let controls = timeline.accessibilityChildren()?.compactMap { $0 as? NSView } ?? []
        try require(controls.count == 3, "The playhead and trim handles are not individually accessible.")
        let preview = root.subviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews)
            .compactMap { $0 as? VideoPreview }.first
        guard let player = preview?.playerLayer.player else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The editor preview has no player."
            ])
        }
        controls[0].setAccessibilityValue(4.0)
        try await waitFor("The editor did not settle at the starting playhead.") {
            abs(player.currentTime().seconds - 4) < 0.001
        }
        let library = RecordingLibrary.shared
        let entry = try library.register(fixture)
        let original = library.settings(entry.id)

        // Press one point past the visible handle, inside the larger drag target.
        let gripOffset: CGFloat = 11
        timeline.mouseDown(with: try mouse(.leftMouseDown, at: 0, xOffset: -gripOffset, in: timeline))
        try require(window.firstResponder === timeline, "Clicking the trim handle did not focus the timeline.")
        timeline.mouseDragged(with: try mouse(.leftMouseDragged, at: 2, xOffset: -gripOffset, in: timeline))
        try require(abs(timeline.start - 2) < 0.001 && library.settings(entry.id) == original,
                    "Dragging the trim start did not preview the range independently of the saved edit.")
        try require(timeline.position == 4, "Dragging the left handle moved the playhead.")
        timeline.mouseUp(with: try mouse(.leftMouseUp, at: 2, xOffset: -gripOffset, in: timeline))
        try require(abs(library.settings(entry.id).start - 2) < 0.001,
                    "Releasing the trim start did not save the new range.")
        try require(timeline.position == 4 && abs(player.currentTime().seconds - 4) < 0.001,
                    "The left trim did not preserve the in-range playhead and preview.")

        try await verifyTrimToolbar(in: window, root: root, timeline: timeline, playhead: controls[0], player: player)
        try require(abs(library.settings(entry.id).start - 2) < 0.001 && library.settings(entry.id).end == timeline.end,
                    "Undo did not save the restored trim range.")
        controls[2].setAccessibilityValue(6.0)
        try require(abs(timeline.end - 6) < 0.001, "The accessible end handle did not update the range.")
        let beforeEndDrag = library.settings(entry.id)
        timeline.mouseDown(with: try mouse(.leftMouseDown, at: 6, xOffset: gripOffset, in: timeline))
        timeline.mouseDragged(with: try mouse(.leftMouseDragged, at: 5, xOffset: gripOffset, in: timeline))
        try require(abs(timeline.end - 5) < 0.001 && library.settings(entry.id) == beforeEndDrag,
                    "Dragging from the outer hit area of the end handle did not preview the new range.")
        try require(timeline.position == 6, "Dragging the right handle moved an excluded playhead before release.")
        timeline.mouseUp(with: try mouse(.leftMouseUp, at: 5, xOffset: gripOffset, in: timeline))
        try require(library.settings(entry.id).end == timeline.end,
                    "Releasing the trim end did not save the new range.")
        try require(timeline.position == timeline.start, "The excluded playhead did not return to the new in point.")
        try await waitFor("The editor preview did not follow the playhead to the new in point.") {
            abs(player.currentTime().seconds - timeline.start) < 0.001
        }
        button("editor.playSelection", in: root)?.performClick(nil)
        controls[0].setAccessibilityValue(7.0)
        try require(abs(timeline.position - 7) < 0.001 && abs(timeline.end - 5) < 0.001
                    && abs(timeline.start - 2) < 0.001, "Seeking outside the cut moved its trim handles.")
        timeline.zoomIn()
        try require(timeline.canZoomOut && abs(timeline.position - 7) < 0.001,
                    "Zooming moved the playhead or failed to scale the timeline.")
        timeline.fit()
        try require(!timeline.canZoomOut, "Fit did not restore the full clip.")

        let output = fixture.deletingLastPathComponent().appending(path: "timeline-trim.mp4")
        let range = CMTimeRange(start: CMTime(seconds: timeline.start, preferredTimescale: 60000),
                                end: CMTime(seconds: timeline.end, preferredTimescale: 60000))
        try await VideoExport.mp4.write(source: fixture, destination: output, range: range)
        let duration = try await AVURLAsset(url: output).load(.duration).seconds
        try require(abs(duration - 3) < 0.04, "The timeline did not export the selected three seconds.")
        print("PASS trim previews preserve the playhead, a committed cut returns an excluded playhead, and the range exports")
    }

    private func verifyClickToSeek(in root: NSView, timeline: EditorTimeline) async throws {
        try await waitFor("The editor did not start playing before the timeline click.", requiresFocus: true) {
            timeline.position > 0.1 && self.button("editor.pause", in: root) != nil
        }
        try require(["menu.undo", "menu.redo", "editor.timeline.trimLeft", "editor.timeline.trimRight"].allSatisfy {
            button($0, in: root)?.isEnabled == false
        }, "A trim tool is enabled during initial playback with no edits.")

        let target = 3.0
        timeline.mouseDown(with: try mouse(.leftMouseDown, at: target, xOffset: 0, in: timeline))
        timeline.mouseUp(with: try mouse(.leftMouseUp, at: target, xOffset: 0, in: timeline))
        try await Task.sleep(for: .milliseconds(300))
        try require(abs(timeline.position - target) < 0.001 && button("editor.playSelection", in: root) != nil,
                    "Clicking the timeline must seek to the target and leave playback paused.")
        try require(button("editor.timeline.trimLeft", in: root)?.isEnabled == true
                    && button("editor.timeline.trimRight", in: root)?.isEnabled == true,
                    "Both trim buttons should be available at a valid paused playhead.")

        NSApp.activate(ignoringOtherApps: true)
        root.window?.makeKeyAndOrderFront(nil)
        try await waitFor("The editor did not regain focus before resuming playback.", requiresFocus: true) {
            root.window?.isKeyWindow == true
        }
        button("editor.playSelection", in: root)?.performClick(nil)
        try await waitFor("The Play button did not resume from the seeked position.", requiresFocus: true) {
            timeline.position > target + 0.1 && self.button("editor.pause", in: root) != nil
        }
        button("editor.pause", in: root)?.performClick(nil)
        print("PASS clicking the timeline pauses at the seeked position and Play resumes from it")
    }

    private func verifyTrimToolbar(in window: NSWindow, root: NSView, timeline: EditorTimeline,
                                   playhead: NSView, player: AVPlayer) async throws {
        guard let undo = button("menu.undo", in: root), let redo = button("menu.redo", in: root),
              let trimLeft = button("editor.timeline.trimLeft", in: root),
              let trimRight = button("editor.timeline.trimRight", in: root),
              let zoomOut = button("editor.timeline.zoomOut", in: root) else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The timeline editing tools are missing."
            ])
        }
        let originalFrame = window.frame
        window.setFrame(NSRect(x: originalFrame.minX, y: originalFrame.minY,
                               width: window.minSize.width, height: originalFrame.height), display: true)
        root.layoutSubtreeIfNeeded()
        let frames = [undo, redo, trimLeft, trimRight, zoomOut].map { root.convert($0.bounds, from: $0) }
        let fits = frames.allSatisfy { root.bounds.contains($0) && $0.width >= 20 }
            && zip(frames, frames.dropFirst()).allSatisfy { $0.0.maxX <= $0.1.minX }
        window.setFrame(originalFrame, display: true)
        root.layoutSubtreeIfNeeded()
        try require(fits && [undo, redo, trimLeft, trimRight].allSatisfy { $0.image != nil },
                    "Timeline tools overlapped or lost their icons at the minimum editor width.")
        try require([trimLeft, trimRight].allSatisfy {
            $0.image?.size == NSSize(width: 16, height: 16) && $0.image?.isTemplate == true
        }, "The trim icons did not load as 16 point template images.")

        let originalEnd = timeline.end
        playhead.setAccessibilityValue(1.0)
        try require(undo.isEnabled && !redo.isEnabled, "The drag did not enable Undo.")
        undo.performClick(nil)
        try require(timeline.start == 0 && timeline.position == 1 && !undo.isEnabled && redo.isEnabled,
                    "Undo changed the playhead or left the wrong history buttons enabled.")
        redo.performClick(nil)
        try await Task.sleep(for: .milliseconds(150))
        try require(timeline.start == 2 && timeline.position == 1 && undo.isEnabled && !redo.isEnabled,
                    "Redo did not preserve the playhead outside the restored range.")
        try require(!trimLeft.isEnabled && !trimRight.isEnabled,
                    "The trim buttons were enabled with the playhead outside the selection.")

        undo.performClick(nil)
        playhead.setAccessibilityValue(2.0)
        trimLeft.performClick(nil)
        try require(timeline.start == 2 && timeline.end == originalEnd && !redo.isEnabled,
                    "Trim Left did not set the start or clear the previous redo branch.")
        playhead.setAccessibilityValue(5.0)
        trimRight.performClick(nil)
        try require(timeline.start == 2 && timeline.end == 5 && timeline.position == 5,
                    "Trim Right did not set the end at the playhead.")

        playhead.setAccessibilityValue(6.0)
        try await waitFor("The editor did not preview the frame beyond the shorter out point.") {
            abs(player.currentTime().seconds - 6) < 0.001
        }
        undo.performClick(nil)
        try await Task.sleep(for: .milliseconds(150))
        try require(timeline.start == 2 && timeline.end == originalEnd && timeline.position == 6
                        && abs(player.currentTime().seconds - 6) < 0.001,
                    "Undo did not restore the out point while preserving the current preview frame.")
        print("PASS four timeline tools fit at minimum width and history preserves the playhead")
    }

    private func verifyTimelinePointers(_ timeline: EditorTimeline) throws {
        let previous = timeline.position
        let playhead = timeline.selection.duration / 2
        timeline.updatePlayback(to: playhead, follow: false)
        defer { timeline.updatePlayback(to: previous, follow: false) }

        let seeker = NSPoint(x: timeline.location(of: playhead / 2), y: timeline.bounds.midY)
        let probes: [(NSPoint, NSEvent.ModifierFlags, NSCursor)] = [
            (NSPoint(x: timeline.location(of: timeline.start) - 11, y: seeker.y), [], .columnResize),
            (NSPoint(x: timeline.location(of: timeline.end) + 11, y: seeker.y), [], .columnResize),
            (NSPoint(x: seeker.x, y: timeline.bounds.maxY - 4), [], .pointingHand),
            (seeker, [], .pointingHand),
            (seeker, .option, .openHand),
            (NSPoint(x: timeline.location(of: playhead), y: seeker.y), [], .openHand),
            (NSPoint(x: seeker.x, y: 2), [], .arrow),
        ]
        for (point, modifiers, cursor) in probes {
            try expectPointer(cursor, over: timeline, at: point, modifiers: modifiers)
        }
        NSCursor.pointingHand.set()
        let outside = NSPoint(x: seeker.x, y: timeline.bounds.maxY + 2)
        timeline.mouseMoved(with: try mouse(.mouseMoved, at: outside, in: timeline))
        try require(NSCursor.current === NSCursor.pointingHand, "The timeline overrode a nearby control's cursor.")

        timeline.mouseDown(with: try mouse(.leftMouseDown, at: seeker, modifiers: .option, in: timeline))
        try require(NSCursor.current === NSCursor.closedHand && timeline.isDragging,
                    "Grabbing the trim range did not show the drag cursor.")
        timeline.mouseUp(with: try mouse(.leftMouseUp, at: seeker, in: timeline))
        try require(NSCursor.current === NSCursor.pointingHand && !timeline.isDragging,
                    "Releasing the trim range left the drag cursor active.")
        print("PASS the timeline distinguishes trim, seek, playhead, range drag, and empty space")
    }

    private func timeline(in view: NSView) -> EditorTimeline? {
        if let timeline = view as? EditorTimeline { return timeline }
        for child in view.subviews {
            if let timeline = timeline(in: child) { return timeline }
        }
        return nil
    }

    private func verifyFilmstripZoom(_ timeline: EditorTimeline) async throws {
        var projection = TimelineProjection(duration: timeline.selection.duration)
        projection.resize(to: timeline.bounds.width)
        try await waitFor("The filmstrip did not load its initial thumbnails.") {
            self.filmstripShowsFrames(timeline, projection: projection)
        }
        timeline.updatePlayback(to: 0, follow: false)
        // Sample before returning to the run loop to capture what zoom draws before decoding.
        for scale: CGFloat in [1.5, 2.25] {
            timeline.zoomIn()
            projection.setZoom(scale, anchoredAt: TimelineProjection.inset)
            try require(filmstripShowsFrames(timeline, projection: projection),
                        "Zooming emptied a previously covered part of the filmstrip.")
        }
        timeline.fit()
        projection.setZoom(1, anchoredAt: TimelineProjection.inset)
        try require(filmstripShowsFrames(timeline, projection: projection), "Fit dropped the existing thumbnails.")
        print("PASS the filmstrip stays filled through consecutive zooms and Fit")
    }

    private func filmstripShowsFrames(_ timeline: EditorTimeline, projection: TimelineProjection) -> Bool {
        guard let bitmap = timeline.bitmapImageRepForCachingDisplay(in: timeline.bounds) else { return false }
        timeline.cacheDisplay(in: timeline.bounds, to: bitmap)
        let y = bitmap.pixelsHigh / 2
        let scale = CGFloat(bitmap.pixelsWide) / timeline.bounds.width
        let tiles = projection.visibleTiles()
        return !tiles.isEmpty && tiles.allSatisfy { tile in
            let left = max(TimelineProjection.inset, tile.x)
            let right = min(timeline.bounds.maxX - TimelineProjection.inset, tile.x + tile.width)
            guard right - left > 2 else { return true }
            return [0.2, 0.4, 0.6, 0.8].contains { fraction in
                let x = Int((left + fraction * (right - left)) * scale)
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return max(color.redComponent, color.greenComponent, color.blueComponent)
                     - min(color.redComponent, color.greenComponent, color.blueComponent) > 0.24
            }
        }
    }

    private func mouse(_ type: NSEvent.EventType, at seconds: Double, xOffset: CGFloat,
                       in timeline: EditorTimeline) throws -> NSEvent {
        try mouse(type, at: NSPoint(x: timeline.location(of: seconds) + xOffset, y: timeline.bounds.midY), in: timeline)
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, modifiers: NSEvent.ModifierFlags = [],
                       in view: NSView) throws -> NSEvent {
        guard let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: modifiers,
                                             timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
                                             eventNumber: 0, clickCount: 1, pressure: 0) else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Could not construct the pointer event."
            ])
        }
        return event
    }


    private func expectPointer(_ expected: NSCursor, over view: NSView, at point: NSPoint,
                               modifiers: NSEvent.ModifierFlags = []) throws {
        view.mouseMoved(with: try mouse(.mouseMoved, at: point, modifiers: modifiers, in: view))
        let actual = NSCursor.current
        try require(actual === expected || (actual.hotSpot == expected.hotSpot
                    && actual.image.tiffRepresentation == expected.image.tiffRepresentation),
                    "Unexpected pointer at \(point) with modifiers \(modifiers.rawValue).")
    }

    private func verifyMinimizedEditor(_ window: NSWindow) async throws {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try await waitFor("The editor did not reach the foreground before minimization.", requiresFocus: true) {
            NSApp.isActive && window.isKeyWindow
        }
        window.miniaturize(nil)
        try await waitFor("AppKit did not minimize the editor to the Dock.") {
            window.isMiniaturized && !window.isVisible
        }

        expectedMinimizedEditor = window
        defer { expectedMinimizedEditor = nil }
        try await reopen()
        try require(sawMinimizedReopen, "Launch Services did not report the minimized editor as a visible window.")
        try await waitFor("The native reopen handler did not restore the same minimized editor.", requiresFocus: true) {
            !window.isMiniaturized && self.editor === window && !self.captureWindowVisible
        }
        print("PASS the native handler restores the minimized editor on a Launch Services reopen")
    }


    private func verifyAreaPointers() async throws {
        guard let display = NSScreen.main?.captureDisplayID else {
            try require(false, "No display for checking selection cursors.")
            return
        }
        let rect = CGRect(x: 100, y: 100, width: 260, height: 180)
        var overlay: RecordingSelectionOverlay?
        let picker = RegionPicker(initial: .display(display, rect), recentAreas: []) { _, recordingOverlay in
            overlay = recordingOverlay
        }
        picker.show()
        defer {
            picker.finish(nil)
            overlay?.close()
        }

        guard let view = selectionSurface else {
            try require(false, "The selection surface did not appear.")
            return
        }
        try verifyGuideStrokes(in: view, selection: rect, offsets: [1.0 / 3, 2.0 / 3])
        let center = NSPoint(x: rect.midX, y: rect.midY)
        try expectPointer(.crosshair, over: view, at: NSPoint(x: 50, y: 50))
        try expectPointer(.openHand, over: view, at: center)
        try expectPointer(.frameResize(position: .topLeft, directions: .all), over: view, at: rect.origin)
        view.mouseDown(with: try mouse(.leftMouseDown, at: center, in: view))
        try require(NSCursor.current === NSCursor.closedHand, "Moving a selection did not show the drag cursor.")
        let moved = NSPoint(x: center.x + 20, y: center.y + 20)
        view.mouseDragged(with: try mouse(.leftMouseDragged, at: moved, in: view))
        try require(NSCursor.current === NSCursor.closedHand, "The drag changed the cursor while crossing the selection.")
        view.mouseUp(with: try mouse(.leftMouseUp, at: moved, in: view))
        try expectPointer(.openHand, over: view, at: moved)
        print("PASS the recording selection distinguishes drawing, moving, and resizing")

        picker.finish(.display(display, rect))
        guard let overlay, let shade = view.subviews.first?.subviews.first else {
            try require(false, "The recording mask did not appear.")
            return
        }
        try await verifyCountdownShade(overlay: overlay, shade: shade, region: .display(display, rect))
        overlay.setStopAction {}
        guard let stop = NSApp.windows.first(where: { $0.title == L10n.text("recording.stop") && $0.isVisible }),
              let stopButton = stop.contentView else {
            try require(false, "The recording stop panel did not appear.")
            return
        }
        try require(!stop.isKeyWindow, "The stop cursor must work even when the panel is not key.")
        try expectPointer(.pointingHand, over: stopButton, at: NSPoint(x: stopButton.bounds.midX, y: stopButton.bounds.midY))
        print("PASS the non-key recording stop panel shows the action cursor")
    }

    private func verifyCrosshair() throws {
        guard let display = NSScreen.main?.captureDisplayID else { return }
        let settings = SettingsStore.shared
        let original = settings.current.areaSelectionGuides
        try settings.update { $0.areaSelectionGuides = "crosshair" }
        defer { try? settings.update { $0.areaSelectionGuides = original } }
        let rect = CGRect(x: 100, y: 100, width: 260, height: 180)
        let picker = RegionPicker(initial: .display(display, rect), recentAreas: []) { _, _ in }
        picker.show()
        defer { picker.finish(nil) }
        guard let view = selectionSurface else {
            try require(false, "The crosshair selection surface did not appear.")
            return
        }
        try verifyGuideStrokes(in: view, selection: rect, offsets: [0.5])
        print("PASS the grid and crosshair strokes occupy one backing pixel on both axes")
    }

    private func verifyGuideStrokes(in view: NSView, selection: CGRect, offsets: [CGFloat]) throws {
        for offset in offsets {
            let x = selection.minX + offset * selection.width
            let y = selection.minY + offset * selection.height
            for (rect, vertical) in [(CGRect(x: x - 2, y: selection.minY + 38, width: 4, height: 16).integral, true),
                                     (CGRect(x: selection.maxX - 24, y: y - 2, width: 16, height: 4).integral, false)] {
                guard let pixels = view.bitmapImageRepForCachingDisplay(in: rect) else {
                    try require(false, "The alignment guide could not be rendered for measurement.")
                    return
                }
                view.cacheDisplay(in: rect, to: pixels)
                let length = vertical ? pixels.pixelsHigh : pixels.pixelsWide
                let cross = vertical ? pixels.pixelsWide : pixels.pixelsHigh
                let occupied = (0..<cross).filter { column in
                    (0..<length).contains { point in
                        let sample = vertical ? pixels.colorAt(x: column, y: point) : pixels.colorAt(x: point, y: column)
                        return (sample?.alphaComponent ?? 0) > 0.2
                    }
                }
                try require(occupied.count == 1, "The rendered guide spans \(occupied.count) backing pixels.")
            }
        }
    }

    private func verifyCountdownShade(overlay: RecordingSelectionOverlay, shade: NSView,
                                      region: CaptureRegion) async throws {
        let countdown = RecordingCountdown(region: region) {}
        let number = countdown.contentView?.subviews.first as? NSTextField
        let initialOpacity = shade.alphaValue
        var fadeNumber: String?
        var fadeDuration: TimeInterval?
        let task = Task { @MainActor in
            await countdown.wait { duration in
                fadeNumber = number?.stringValue
                fadeDuration = duration
                overlay.lightenMask(over: duration)
            }
        }
        defer { task.cancel() }

        try await waitFor("The countdown did not advance to 2.") { number?.stringValue == "2" }
        try require(initialOpacity > 0.38 && shade.alphaValue == initialOpacity && fadeDuration == nil,
                    "The mask was already lightening before the final countdown second.")
        try await waitFor("The countdown did not start the mask transition.") { fadeDuration != nil }
        try require(fadeNumber == "1" && (fadeDuration ?? 0) > 0 && (fadeDuration ?? 0) <= 1,
                    "The fade must start with the final second and fit inside it.")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try await waitFor("The mask did not display an intermediate opacity.") {
                guard let opacity = shade.layer?.presentation()?.opacity else { return false }
                return opacity > 0.12 && opacity < Float(initialOpacity) - 0.02
            }
        }
        let completed = await task.value
        try require(completed && abs(shade.alphaValue - 0.10) < 0.001,
                    "The mask did not finish at its recording opacity.")
        print("PASS the darker mask holds through 2 and lightens during 1")
    }

    private var selectionSurface: NSView? {
        NSApp.windows.first {
            $0.title == L10n.text("area.capture") && $0.isVisible && ($0.screen?.captureDisplayID == NSScreen.main?.captureDisplayID)
        }?.contentView
    }

    private func verifyPendingWindowRestore() async throws {
        var pendingLookup: CheckedContinuation<Void, Never>?
        var lookupReturned = false
        var selection: CaptureRegion?
        let picker = RegionPicker(initial: nil, recentAreas: []) { region, overlay in
            selection = region
            overlay?.close()
        }
        picker.show {
            await withCheckedContinuation { pendingLookup = $0 }
            // Let AppKit observe the result after the lookup's main-actor job returns.
            DispatchQueue.main.async { lookupReturned = true }
            return nil
        }
        defer {
            picker.finish(nil)
            pendingLookup?.resume()
        }

        try await waitFor("The recent window lookup did not start.") { pendingLookup != nil }
        guard let toolbar = NSApp.windows.first(where: { $0.isVisible && $0.title == L10n.text("recording.toolbar") }),
              let content = toolbar.contentView,
              let surface = selectionSurface,
              let record = button("recording.record", in: content),
              let fullScreen = button("recording.fullScreen", in: content) else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The recording toolbar did not appear while the window lookup was pending.",
            ])
        }
        try require(!record.isEnabled, "A window recording was available before its target was restored.")
        let point = NSPoint(x: surface.bounds.midX, y: surface.bounds.midY)
        try expectPointer(.arrow, over: surface, at: point)

        fullScreen.performClick(nil)
        try require(record.isEnabled, "Switching to full screen did not enable recording.")
        try expectPointer(.pointingHand, over: surface, at: point)
        pendingLookup?.resume()
        pendingLookup = nil
        try await waitFor("The recent window lookup did not return.") { lookupReturned }
        record.performClick(nil)
        if case .display(_, nil)? = selection {
            print("PASS a late window lookup cannot override full-screen selection")
        } else {
            try require(false, "The window lookup overwrote the selected full-screen recording mode.")
        }
    }

    private func verifyDismissedWindowRestore() async throws {
        var pendingLookup: CheckedContinuation<Void, Never>?
        var lookupWasCanceled: Bool?
        var dismissals = 0
        let picker = RegionPicker(initial: nil, recentAreas: []) { region, overlay in
            if region == nil { dismissals += 1 }
            overlay?.close()
        }
        picker.show {
            await withCheckedContinuation { pendingLookup = $0 }
            let wasCanceled = Task.isCancelled
            // Observe the completed main-actor job, including any changes it made to the picker.
            DispatchQueue.main.async { lookupWasCanceled = wasCanceled }
            return nil
        }
        defer {
            picker.finish(nil)
            pendingLookup?.resume()
        }

        try await waitFor("The dismissed window check did not start its lookup.") { pendingLookup != nil }
        try require(recorderToolbarVisible, "The toolbar did not show before dismissal.")
        picker.finish(nil)
        pendingLookup?.resume()
        pendingLookup = nil
        try await waitFor("The dismissed window lookup did not finish.") { lookupWasCanceled != nil }
        try require(lookupWasCanceled == true && !recorderToolbarVisible && dismissals == 1,
                    "A dismissed picker kept its lookup active or showed recording controls again.")
        print("PASS dismissing the picker cancels the window lookup and keeps the toolbar closed")
    }

    private func button(_ title: String, in view: NSView) -> NSButton? {
        let text = L10n.text(title)
        return descendant(NSButton.self, in: view) {
            $0.toolTip == text || $0.toolTip?.hasPrefix(text + "  ") == true
        }
    }

    private func descendant<T: NSView>(_ type: T.Type, in view: NSView, where predicate: (T) -> Bool = { _ in true }) -> T? {
        if let match = view as? T, predicate(match) { return match }
        for subview in view.subviews {
            if let match = descendant(type, in: subview, where: predicate) { return match }
        }
        return nil
    }

    private func key(_ character: String, in window: NSWindow, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0) else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not construct a key event."])
        }
        return event
    }

    private func reopen(background: Bool = false) async throws {
        let previous = reopenCount
        try open(background ? ["-g"] : [])
        try await waitFor("Launch Services did not deliver a reopen event.") { self.reopenCount > previous }
        if !background && !reopenedWhileActive {
            let message = "Launch Services delivered a foreground reopen while the test app was inactive."
            try checkForegroundLoss(message)
            try require(false, message)
        }
    }

    private func open(_ arguments: [String]) throws {
        let command = Process()
        command.executableURL = URL(filePath: "/usr/bin/open")
        command.arguments = ["-a", Bundle.main.bundleURL.path] + arguments
        try command.run()
    }

    private func require(_ condition: Bool, _ message: String) throws {
        guard condition else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private func waitFor(_ message: String, requiresFocus: Bool = false, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            if requiresFocus { try checkForegroundLoss(message) }
            try require(.now < deadline, message)
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func checkForegroundLoss(_ operation: String) throws {
        guard resignedActive, !NSApp.isActive, let foreground = NSWorkspace.shared.frontmostApplication,
              foreground.processIdentifier != NSRunningApplication.current.processIdentifier else { return }
        throw ForegroundInterruption(operation: operation,
                                     application: foreground.localizedName ?? foreground.bundleIdentifier ?? "another app")
    }

    private func finish(_ status: Int32) -> Never {
        Recorder.shared.dismissPicker()
        NSApp.windows.forEach { $0.close() }
        if let identifier = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: identifier)
        }
        if NSApp.isActive { previousApp?.activate() }
        exit(status)
    }
}

@main
private struct Main {
    @MainActor
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3, Bundle.main.bundleURL.pathExtension == "app" else {
            fatalError("Run the window check from its temporary app bundle.")
        }
        let home = URL(filePath: args[1]).resolvingSymlinksInPath().path + "/"
        guard [URL.applicationSupportDirectory, URL.moviesDirectory, URL.cachesDirectory].allSatisfy({
            $0.resolvingSymlinksInPath().path.hasPrefix(home)
        }) else {
            fatalError("The window check requires an isolated history and recording directory.")
        }
        let delegate = WindowFlowCheck(fixture: URL(filePath: args[2]).resolvingSymlinksInPath())
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
