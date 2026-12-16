import AppKit
import AVFoundation
import AVKit
import ScreenCaptureKit

private struct ForegroundInterruption: LocalizedError {
    let operation: String
    let application: String

    var errorDescription: String? { "\(operation) Desktop focus moved to \(application)." }
}

@MainActor
private final class WindowFlowCheck: NSObject, NSApplicationDelegate {
    private let fixture: URL
    private let portraitFixture: URL
    private let previousApp = NSWorkspace.shared.frontmostApplication
    private var reopenCount = 0
    private var reopenedWhileActive = false
    private var resignedActive = false
    private weak var expectedMinimizedEditor: NSWindow?
    private var sawMinimizedReopen = false

    init(fixture: URL, portraitFixture: URL) {
        self.fixture = fixture
        self.portraitFixture = portraitFixture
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
        Recorder.shared.openOriginal(fixture)
        let visibleEditors = NSApp.windows.filter { $0.title == fixture.lastPathComponent && $0.isVisible }
        try require(visibleEditors.count == 1 && visibleEditors.first === openedEditor,
                    "Opening the same recording created a duplicate editor.")
        print("PASS opening the same recording reuses its editor window")
        try await verifyTimeline(in: openedEditor)

        try await reopen()
        try require(editor === openedEditor && !captureWindowVisible,
                    "Reopening over the visible editor changed the active window flow.")
        print("PASS reopening over the editor keeps the editor open")

        try await verifyMinimizedEditor(openedEditor)
        try await verifyIndependentResults(from: openedEditor)
        try await verifyHistoryViewport()
        try await verifyDockWindows()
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
        try FileManager.default.copyItem(at: portraitFixture, to: secondSource)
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
        let pendingMedia = NSApp.windows.first { $0.title == baseName }?.contentView
            .flatMap { descendant(PreviewMediaFrame.self, in: $0) }
        try require(pendingMedia?.isHidden == true && pendingMedia?.superview.map(usesWindowBackground) == true,
                    "The export progress view did not use the window background.")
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
        try await verifyNeutralPreviews(landscape: first, portrait: second, exported: playerView)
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
        try await verifyHistorySelection(source: secondSource)
        for window in NSApp.windows where window.isVisible && window.canBecomeMain { window.close() }
        print("PASS closing the current editor keeps other editors and conversion results open")
    }

    private func verifyNeutralPreviews(landscape: NSWindow, portrait: NSWindow, exported: AVPlayerView) async throws {
        guard let landscapePreview = landscape.contentView.flatMap({ descendant(VideoPreview.self, in: $0) }),
              let portraitPreview = portrait.contentView.flatMap({ descendant(VideoPreview.self, in: $0) }),
              let resultMedia = exported.superview as? PreviewMediaFrame, let resultPreview = resultMedia.superview,
              let result = resultPreview.superview,
              let footer = result.subviews.compactMap({ $0 as? NSStackView }).first else {
            try require(false, "The editor or export result did not install its preview and footer.")
            return
        }
        let horizontal = landscapePreview.sourceSize
        let vertical = portraitPreview.sourceSize
        try require(horizontal.width > horizontal.height && vertical.height > vertical.width,
                    "The preview check did not open both landscape and portrait media.")
        try require(resultMedia.frame.height > resultMedia.frame.width && resultMedia.frame.minX > resultPreview.bounds.minX,
                    "The portrait result did not leave centered side margins.")

        let initialAppearance = NSApp.appearance
        defer { NSApp.appearance = initialAppearance }
        for appearance in [Kap2Appearance.light, .dark] {
            appearance.apply()
            try await waitFor("The previews did not inherit \(appearance) appearance and apply their frame styles.") {
                usesWindowBackground(footer) && usesWindowBackground(resultPreview)
                    && resultPreview.effectiveAppearance.kap2IsDark == (appearance == .dark)
                    && showsFittedOutline(resultMedia, in: resultPreview)
                    && [landscapePreview, portraitPreview].allSatisfy { preview in
                        guard let media = preview.subviews.first, let layer = media.layer else { return false }
                        let frame = media.frame
                        return preview.effectiveAppearance.kap2IsDark == (appearance == .dark)
                            && usesWindowBackground(preview) && !frame.isEmpty
                            && abs(frame.midX - preview.bounds.midX) < 1
                            && abs(frame.midY - preview.bounds.midY) < 1
                            && preview.playerLayer.superlayer === layer && layer.borderWidth == 0
                            && layer.sublayers?.allSatisfy { $0.borderWidth == 0 } == true
                    }
            }
        }
        print("PASS editor previews are borderless and the export result retains its fitted outline in both appearances")
    }

    private func usesWindowBackground(_ view: NSView) -> Bool {
        view.window?.backgroundColor == .windowBackgroundColor && view.appearance == nil
            && !(view.layer is CAGradientLayer) && (view.layer?.backgroundColor?.alpha ?? 0) == 0
    }

    private func showsFittedOutline(_ media: PreviewMediaFrame, in preview: NSView) -> Bool {
        guard !media.isHidden, !media.bounds.isEmpty, media.superview === preview,
              let layer = media.layer, layer.masksToBounds,
              let outline = layer.sublayers?.first(where: { $0.borderWidth > 0 }) else { return false }
        var expectedColor: CGColor?
        media.effectiveAppearance.performAsCurrentDrawingAppearance {
            expectedColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
        }
        let pixel = 1 / (media.window?.backingScaleFactor ?? 1)
        let viewport = preview.bounds.insetBy(dx: -pixel / 2, dy: -pixel / 2)
        return abs(media.frame.midX - preview.bounds.midX) < 1 && abs(media.frame.midY - preview.bounds.midY) < 1
            && viewport.contains(media.frame) && outline.frame == media.bounds
            && outline.cornerRadius == layer.cornerRadius && outline.borderColor == expectedColor
            && abs(outline.borderWidth - pixel) < 0.01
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

    private func verifyHistorySelection(source: URL) async throws {
        var opened: URL?
        let history = LibraryWindow { opened = $0 }
        history.present()
        defer { history.close() }
        guard let window = history.window as? HistoryNavigationWindow, let view = window.contentView,
              let list = descendant(HistoryTable.self, in: view),
              let table = descendant(NSTableView.self, in: list),
              let player = descendant(AVPlayerView.self, in: view),
              let media = player.superview as? PreviewMediaFrame,
              let preview = media.superview else {
            try require(false, "Recording History did not install a keyboard handler.")
            return
        }
        try await waitFor("Recording History did not display the exported recording on the window background.") {
            guard let historyURL = (player.player?.currentItem?.asset as? AVURLAsset)?.url,
                  let id = list.selectedID,
                  let row = table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: false) as? HistoryRow else {
                return false
            }
            return historyURL.resolvingSymlinksInPath() == source.resolvingSymlinksInPath()
                && usesWindowBackground(preview) && showsFittedOutline(media, in: preview)
                && descendant(NSImageView.self, in: row)?.image != nil && row.entryID == id
        }
        try require(player.player?.rate == 0, "A history selection started playing automatically.")
        let before = list.selectedID
        try require(window.handleShortcut(key(DesktopShortcut.down.key, in: window)), "History did not handle Down Arrow.")
        guard let selected = list.selectedID, selected != before else {
            try require(false, "Down Arrow did not select the next recording.")
            return
        }
        let expected = try RecordingLibrary.shared.sourceURL(selected)
        try await waitFor("Changing the gallery selection did not switch the preview.") {
            (player.player?.currentItem?.asset as? AVURLAsset)?.url.resolvingSymlinksInPath() == expected.resolvingSymlinksInPath()
        }
        var highlighted = 0
        table.enumerateAvailableRowViews { _, index in
            if (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? HistoryRow)?.isSelected == true {
                highlighted += 1
            }
        }
        try require(table.selectedRowIndexes.count == 1 && highlighted == 1 && player.player?.rate == 0,
                    "Switching recordings did not keep one highlighted row and a paused preview.")
        try require(window.handleShortcut(key("\r", in: window)), "History did not handle Return.")
        try await waitFor("Return did not edit the highlighted recording.") { opened == expected }
        print("PASS the exported recording opens in history with its thumbnail and a neutral preview")
        print("PASS history arrows switch the paused preview and Return edits the matching recording")
    }

    private func verifyDockWindows() async throws {
        let directory = fixture.deletingLastPathComponent()
        let library = LibraryWindow(library: RecordingLibrary(file: directory.appending(path: "dock-recordings.json"))) { _ in }
        let exports = ExportHistoryWindow(history: ExportHistory(file: directory.appending(path: "dock-exports.json")))
        let recoveryStore = RecordingRecovery(directory: directory.appending(path: "dock-recovery"))
        try recoveryStore.create(destination: directory.appending(path: "interrupted-recording.mp4"))
        let recovery = RecoveryWindow(recovery: recoveryStore, onOpen: { _ in }, onStop: {}, onQuit: {})
        guard let libraryWindow = library.window, let exportWindow = exports.window, let recoveryWindow = recovery.window else {
            try require(false, "The history and recovery controllers did not create their windows.")
            return
        }
        let preferences = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 455, height: 480),
                                   styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        preferences.isReleasedWhenClosed = false
        let nativePreferences = Unmanaged.passUnretained(preferences).toOpaque()
        let preferencesContent = preferences.contentView
        kap2ConfigurePreferencesTitlebar(nativePreferences, { _ in })
        if #available(macOS 26.0, *) {
            let split = preferences.contentViewController?.children.first as? NSSplitViewController
            try require(preferences.styleMask.contains(.fullSizeContentView)
                        && split?.splitViewItems.first?.behavior == .sidebar
                        && split?.splitViewItems.last?.automaticallyAdjustsSafeAreaInsets == true
                        && split?.splitViewItems.last?.viewController.view.subviews.first === preferencesContent,
                        "Preferences did not mount its existing content beside the system sidebar.")
            try verifySidebarWindowBackground(preferences)
        }

        let windows: [(window: NSWindow, present: () -> Void)] = [
            (libraryWindow, library.present), (exportWindow, exports.present), (recoveryWindow, recovery.present),
            (preferences, { kap2PresentDockWindow(nativePreferences) }),
        ]
        try await waitFor("Kap2 did not return to menu-bar mode before opening the Dock windows.") {
            NSApp.activationPolicy() == .accessory
        }
        for (window, present) in windows {
            present()
            try require(window.isVisible && window.canBecomeMain && !window.isExcludedFromWindowsMenu
                        && !window.title.isEmpty && NSApp.activationPolicy() == .regular,
                        "\(window.title) did not enter Dock mode when opened on its own.")
            if window === recoveryWindow { try verifyRecoveryScroller(in: window, store: recoveryStore) }
            if window === preferences {
                // Tauri hides its persistent Preferences window on close.
                preferences.orderOut(nil)
                kap2RestoreMenuBarModeIfIdle()
            } else {
                window.close()
            }
            try await waitFor("Closing \(window.title) did not restore menu-bar mode.") {
                NSApp.activationPolicy() == .accessory
            }
        }
        print("PASS each history, recovery, and Preferences window enters Dock mode independently")

        library.present()
        exports.present()
        libraryWindow.miniaturize(nil)
        try await waitFor("Recording History did not minimize to the Dock.") { libraryWindow.isMiniaturized }
        exportWindow.close()
        // Wait for the idle policy check scheduled by the close.
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        try require(NSApp.activationPolicy() == .regular, "A minimized history window lost its Dock icon.")
        library.present()
        try await waitFor("Showing Recording History did not restore the same minimized window.") {
            libraryWindow.isVisible && !libraryWindow.isMiniaturized
        }
        libraryWindow.close()
        try await waitFor("Closing the last restored window did not restore menu-bar mode.") {
            NSApp.activationPolicy() == .accessory
        }
        print("PASS a minimized history remains in Dock mode and can be restored")
    }

    private func verifyRecoveryScroller(in window: NSWindow, store: RecordingRecovery) throws {
        guard let root = window.contentView, let scroll = descendant(NSScrollView.self, in: root),
              let document = scroll.documentView else {
            try require(false, "Recording Recovery did not install its scroll view.")
            return
        }
        scroll.scrollerStyle = .legacy
        try require(scroll.scrollerStyle == .overlay,
                    "Recording Recovery should retain its overlay scroller when AppKit reapplies a style.")
        let clip = scroll.contentView
        func verifyLayout(overflows: Bool) throws {
            root.layoutSubtreeIfNeeded()
            guard let row = descendant(HistoryRow.self, in: document) else {
                try require(false, "Recording Recovery did not show its recovery card.")
                return
            }
            let card = root.convert(row.bounds, from: row)
            try require(abs(card.midX - root.bounds.midX) < 1 && abs(clip.bounds.width - scroll.bounds.width) < 1
                        && (document.bounds.height > clip.bounds.height) == overflows,
                        "The recovery cards should stay centered and use the full scroll viewport.")
        }

        try verifyLayout(overflows: false)
        for index in 0..<8 {
            try store.create(destination: store.directory.appending(path: "interrupted-\(index).mp4"))
        }
        try verifyLayout(overflows: true)
        let initial = clip.bounds.minY
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: document.bounds.maxY - clip.bounds.height))
        scroll.reflectScrolledClipView(clip)
        try require(clip.bounds.minY > initial && scroll.verticalScroller?.controlSize == .small
                    && scroll.verticalScroller?.isEnabled == true,
                    "Recording Recovery did not scroll the overflow with a small overlay scroller.")
        print("PASS Recording Recovery keeps symmetric card margins with and without overflow")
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
        let portraitFingerprint = try RecordingEntry.Fingerprint(portraitFixture)
        let legacyPresets = [0: "ocean", 1: "carbon", count - 1: "sage"]
        var catalog = Catalog(entries: [])
        var exports: [ExportHistory.Entry] = []
        for index in 0...count {
            let source = dir.appending(path: "recording-\(index).mp4")
            let filename = index.isMultiple(of: 2) ? "clip-\(index).mp4"
                : "Kap2-\(index)-a-long-name-that-leaves-less-room-for-export-actions-edited.mp4"
            let output = dir.appending(path: filename)
            let isPortrait = index == count - 1
            if index < count {
                try files.linkItem(at: isPortrait ? portraitFixture : fixture, to: source)
                try files.linkItem(at: fixture, to: output)
            }
            let date = Date(timeIntervalSinceReferenceDate: Double(index))
            catalog.entries.append(RecordingEntry(id: UUID(), path: source.path, addedAt: date, recordedAt: date,
                                                  fingerprint: isPortrait ? portraitFingerprint : fingerprint,
                                                  backdropPresetID: legacyPresets[index]))
            exports.append(ExportHistory.Entry(id: UUID(), source: fixture, output: output, format: .mp4, date: date, status: .completed))
        }
        let recordingsFile = dir.appending(path: "recordings.json")
        let exportsFile = dir.appending(path: "exports.json")
        try JSONEncoder().encode(catalog).write(to: recordingsFile)
        try JSONEncoder().encode(exports.reversed()).write(to: exportsFile)
        let library = RecordingLibrary(file: recordingsFile)
        let exportHistory = ExportHistory(file: exportsFile)

        var opened: URL?
        let recordingWindow = LibraryWindow(library: library) { opened = $0 }
        recordingWindow.present()
        defer { recordingWindow.close() }
        guard let window = recordingWindow.window as? HistoryNavigationWindow, let root = window.contentView,
              let toolbar = window.toolbar,
              let toggle = toolbar.items.first(where: { $0.label == L10n.text("history.recording.toggleList") })?.view as? NSButton,
              let openVideo = toolbar.items.first(where: { $0.label == L10n.text("menu.openVideo") })?.view as? NSButton,
              let split = descendant(NSSplitView.self, in: root),
              let list = descendant(HistoryTable.self, in: split),
              let recording = descendant(NSTableView.self, in: list),
              let scroll = recording.enclosingScrollView,
              let player = descendant(AVPlayerView.self, in: root),
              let media = player.superview as? PreviewMediaFrame, let preview = media.superview,
              let previewPane = preview.superview else {
            try require(false, "Recording History did not install its preview and list.")
            return
        }
        try require(window.isVisible && recording.numberOfRows == 0 && media.isHidden && usesWindowBackground(previewPane),
                    "Recording History waited for file checks before showing its window.")
        window.appearance = NSAppearance(named: .aqua)
        try await waitFor("Recording History did not filter the missing file.") { recording.numberOfRows == count }
        let first = catalog.entries[count - 1].id
        let last = catalog.entries[0].id
        func duration(_ id: UUID) -> Double? { library.recordings.first { $0.id == id }?.duration }
        func thumbnail(at index: Int) -> (NSSize, NSImageView)? {
            guard let row = recording.view(atColumn: 0, row: index, makeIfNecessary: false),
                  let poster = descendant(NSImageView.self, in: row), let image = poster.image else { return nil }
            return (image.size, poster)
        }
        try await waitFor("The first visible recording did not load a preview.") { duration(first) != nil }
        guard let (portraitSize, portrait) = thumbnail(at: 0),
              let firstRow = recording.view(atColumn: 0, row: 0, makeIfNecessary: false) as? RecordingHistoryRow else {
            try require(false, "The first recording did not draw its thumbnail.")
            return
        }
        root.layoutSubtreeIfNeeded()
        try verifyRecordingHistoryToolbar(window, toggle: toggle, openVideo: openVideo)
        try verifyRecordingHistoryPane(media, preview: preview, in: previewPane)
        let firstCardTop = firstRow.convert(firstRow.bounds, to: nil).maxY
        let previewTop = preview.convert(preview.bounds, to: nil).maxY
        try require(abs(previewTop - firstCardTop) <= 1 / window.backingScaleFactor,
                    "The preview area did not align with the first recording card.")
        if #available(macOS 26.0, *) {
            let controller = window.contentViewController?.children.first as? NSSplitViewController
            try require(window.styleMask.contains(.fullSizeContentView)
                        && window.toolbarStyle == .unified
                        && controller?.splitViewItems.first?.behavior == .sidebar
                        && controller?.splitViewItems.last?.automaticallyAdjustsSafeAreaInsets == true,
                        "Recording History did not install a full-height system sidebar.")
            let titlebarBottom = window.contentLayoutRect.maxY
            let scrollTop = scroll.convert(scroll.bounds, to: nil).maxY
            try require(scrollTop > titlebarBottom && firstCardTop <= titlebarBottom
                        && scroll.contentInsets.top >= scrollTop - titlebarBottom,
                        "The recording list did not extend under the titlebar while keeping its first card inset.")
            let header = controller?.splitViewItems.first?.viewController.view.subviews
                .compactMap { $0 as? NSVisualEffectView }.first
            try require(header?.material == .titlebar && header?.blendingMode == .withinWindow && header?.maskImage != nil,
                        "The sidebar titlebar did not use a fading system material over the scrolling thumbnails.")
            try verifySidebarWindowBackground(window)
        }
        try await verifyHistoryPlayback(in: window, preview: player, table: recording)
        window.appearance = NSAppearance(named: .darkAqua)
        try await waitFor("Recording History did not follow the dark window appearance for a legacy recording.") {
            window.effectiveAppearance.kap2IsDark && previewPane.effectiveAppearance.kap2IsDark
                && portrait.effectiveAppearance.kap2IsDark && showsFittedOutline(media, in: preview)
        }
        window.appearance = NSAppearance(named: .aqua)
        let rootTop = root.convert(root.bounds, to: nil).maxY
        try require(abs(split.convert(split.bounds, to: nil).maxY - rootTop) < 1,
                    "Recording History added another toolbar above the content.")
        try await waitFor("Recording History did not return to the light window appearance.") {
            !previewPane.effectiveAppearance.kap2IsDark && !portrait.effectiveAppearance.kap2IsDark
                && showsFittedOutline(media, in: preview)
        }
        let cardSize = portrait.bounds.size
        let sourceName = try library.sourceURL(first).lastPathComponent
        try require(descendant(NSTextField.self, in: firstRow) == nil && firstRow.toolTip == nil
                    && firstRow.accessibilityLabel() == sourceName,
                    "The recording card leaked visible metadata or lost its accessible name.")
        try require(descendant(NSTextField.self, in: previewPane) { $0.stringValue == sourceName } != nil,
                    "The selected recording name was missing from the preview pane.")
        func previewPaneFrame() -> NSRect { root.convert(previewPane.bounds, from: previewPane) }
        func listFrame() -> NSRect { root.convert(list.bounds, from: list) }
        try require(portraitSize.height > portraitSize.width && abs(cardSize.width / cardSize.height - 16 / 9) < 0.01
                    && abs(cardSize.width - firstRow.bounds.width) < 1,
                    "The 16:9 card did not fill the row or preserve the portrait video.")
        let paneGap = previewPaneFrame().minX - listFrame().maxX
        try require(split.isVertical && paneGap >= -0.5 && paneGap <= split.dividerThickness + 0.5
                    && abs(previewPaneFrame().maxX - root.bounds.maxX) < 1,
                    "The preview did not occupy the pane beside the recording list.")
        if #available(macOS 26.0, *) {
            let toggleFrame = toggle.convert(toggle.bounds, to: nil)
            try require(toggleFrame.minX >= listFrame().minX && toggleFrame.maxX <= listFrame().maxX,
                        "The recording list toggle did not sit above the sidebar.")
        }
        let narrowScrollerWidth = NSScroller.scrollerWidth(for: .small, scrollerStyle: scroll.scrollerStyle)
        try require(scroll.hasVerticalScroller && !scroll.hasHorizontalScroller
                    && scroll.verticalScroller?.controlSize == .small
                    && abs((scroll.verticalScroller?.frame.width ?? 0) - narrowScrollerWidth) < 1,
                    "The recording list did not use the system's small vertical scroller size.")
        if let screen = window.screen, screen.visibleFrame.width >= 960, screen.visibleFrame.height >= 700 {
            try require(root.bounds.width >= 950 && root.bounds.height >= 630 && (190...210).contains(listFrame().width),
                        "Recording History opened with content \(root.bounds.size) and a \(listFrame().width)-point list.")
        }
        try require(recording.view(atColumn: 0, row: count - 1, makeIfNecessary: false) == nil && duration(last) == nil,
                    "An offscreen recording created a cell or loaded media before it was visible.")
        recording.scrollRowToVisible(count - 1)
        try await waitFor("Scrolling did not load the newly visible recording.") { duration(last) != nil }
        guard let (landscapeSize, _) = thumbnail(at: count - 1) else {
            try require(false, "The newly visible recording did not draw its thumbnail.")
            return
        }
        try require(landscapeSize.width > landscapeSize.height && list.selectedID == first
                    && (player.player?.currentItem?.asset as? AVURLAsset)?.url.lastPathComponent == sourceName,
                    "A newly visible recording inherited the previous recording's preview.")
        try require(duration(catalog.entries[count / 2].id) == nil, "Scrolling eagerly loaded recordings outside the viewport.")

        let rowRect = recording.rect(ofRow: count - 1)
        let lastURL = try library.sourceURL(last)
        list.select(at: recording.convert(NSPoint(x: rowRect.midX, y: rowRect.midY), to: nil))
        try await waitFor("Selecting a visible row did not update the paused preview.") {
            list.selectedID == last && (player.player?.currentItem?.asset as? AVURLAsset)?.url == lastURL
                && player.player?.rate == 0 && media.frame.width > media.frame.height
        }
        try verifyRecordingHistoryPane(media, preview: preview, in: previewPane)
        let originalFrame = window.frame
        let originalListWidth = listFrame().width
        split.setPosition(originalListWidth + 32, ofDividerAt: 0)
        root.layoutSubtreeIfNeeded()
        try require(listFrame().width > originalListWidth + 20, "The recording list divider did not move.")
        recording.scrollRowToVisible(count - 1)
        try await waitFor("Widening the list did not resize its cards proportionally.") {
            guard let (_, card) = thumbnail(at: count - 1) else { return false }
            return card.bounds.width > cardSize.width + 20
                && abs(card.bounds.width / card.bounds.height - 16 / 9) < 0.01
        }
        window.setContentSize(NSSize(width: 610, height: 400))
        root.layoutSubtreeIfNeeded()
        if #available(macOS 26.0, *) { try verifySidebarWindowBackground(window) }
        try verifyRecordingHistoryToolbar(window, toggle: toggle, openVideo: openVideo)
        try verifyRecordingHistoryPane(media, preview: preview, in: previewPane)
        try require(previewPaneFrame().width >= 359 && abs(previewPaneFrame().maxX - root.bounds.maxX) < 1,
                    "The preview pane lost its minimum width or alignment in a narrow window.")
        let narrowFrame = window.frame
        let toggleFrame = toggle.convert(toggle.bounds, to: nil)
        let expandedIcon = toggle.image
        toggle.performClick(nil)
        try await waitFor("Collapsing the list did not expand the preview within the same window.") {
            root.layoutSubtreeIfNeeded()
            return abs(previewPaneFrame().width - root.bounds.width) < 1 && window.frame == narrowFrame
        }
        if #available(macOS 26.0, *) {
            let collapsedToggleFrame = toggle.convert(toggle.bounds, to: nil)
            try require(toggle.window === window && !toggle.isHiddenOrHasHiddenAncestor
                        && abs(collapsedToggleFrame.midX - toggleFrame.midX) <= 1
                        && abs(collapsedToggleFrame.midY - toggleFrame.midY) <= 1,
                        "The sidebar toggle shifted or disappeared after collapsing the recording list.")
        }
        try require(toggle.image !== expandedIcon && toggle.accessibilityLabel() == L10n.text("history.recording.showList"),
                    "The sidebar toggle did not show its expand action when collapsed.")
        try verifyRecordingHistoryPane(media, preview: preview, in: previewPane)
        try await verifyHistoryPlayback(in: window, preview: player)
        toggle.performClick(nil)
        try await waitFor("Restoring the recording list did not keep the selected preview.") {
            root.layoutSubtreeIfNeeded()
            return previewPaneFrame().minX >= 167 && window.frame == narrowFrame
                && list.selectedID == last && (player.player?.currentItem?.asset as? AVURLAsset)?.url == lastURL
        }
        try require(toggle.image === expandedIcon && toggle.accessibilityLabel() == L10n.text("history.recording.hideList"),
                    "The sidebar toggle did not show its collapse action after restoring the list.")
        window.setFrame(originalFrame, display: true)
        openVideo.performClick(nil)
        var panel: NSOpenPanel?
        try await waitFor("Open Video in the toolbar did not bring up its native picker.") {
            panel = (window.attachedSheet as? NSOpenPanel) ?? NSApp.windows.compactMap { $0 as? NSOpenPanel }.first { $0.isVisible }
            return panel != nil
        }
        panel?.cancel(nil)
        try await waitFor("The recording history picker did not dismiss.") { panel?.isVisible == false }
        let previous = catalog.entries[1].id
        let expected = try library.sourceURL(previous)
        try require(window.handleShortcut(key(DesktopShortcut.up.key, in: window)) && list.selectedID == previous,
                    "Up Arrow did not select the previous visible recording.")
        try require(usesWindowBackground(previewPane), "A legacy preset changed the history pane background.")
        try require(window.handleShortcut(key("\r", in: window)), "Return did not handle the selected recording.")
        try await waitFor("Return did not open the recorded source.") { opened == expected }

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
        try verifyExportActionAlignment(export, rows: 0..<2)
        let initialWidth = export.bounds.width
        window.setContentSize(NSSize(width: window.minSize.width, height: root.bounds.height))
        try await waitFor("Export History did not fit the narrower window.") {
            export.bounds.width < initialWidth - 100
        }
        try verifyExportActionAlignment(export, rows: 0..<2)
        export.scrollRowToVisible(count - 1)
        try await waitFor("The offscreen export did not render after scrolling.") {
            (export.view(atColumn: 0, row: count - 1, makeIfNecessary: false) as? HistoryRow)?.entryID == exports[0].id
        }
        try verifyExportActionAlignment(export, rows: (count - 2)..<count)
        let pending = UUID()
        let pendingFile = dir.appending(path: "pending.mp4")
        exportHistory.begin(pending, source: fixture, output: pendingFile, format: .mp4, cancel: {})
        try await waitFor("An in-progress export was hidden before creating its file.") { export.numberOfRows == count + 1 }
        export.scrollRowToVisible(0)
        try await waitFor("The in-progress export did not scroll into view.") {
            (export.view(atColumn: 0, row: 0, makeIfNecessary: false) as? HistoryRow)?.entryID == pending
        }
        try verifyExportActionAlignment(export, rows: 0..<1)
        exportHistory.finish(pending, status: .canceled)
        try await waitFor("The canceled export with no result was not removed.") { export.numberOfRows == count }
        try verifyHistoryScroller(in: window, table: export)
        print("PASS both histories show before file validation and load visible items on scroll")
        print("PASS Recording History uses a compact sidebar control and a continuous preview pane")
        print("PASS history thumbnails, video outline, and metadata follow light and dark window appearances")
        print("PASS Space plays, pauses, and restarts history video with thumbnail focus or a collapsed list")
        print("PASS Recording History previews beside 16:9 rows and resizes and collapses the list")
        print("PASS Export History keeps symmetric card margins and a small scrollbar at the window edge")
        print("PASS export actions stay right-aligned with long and short names, resizing, scrolling, and job progress")
    }

    private func verifyHistoryPlayback(in window: NSWindow, preview: AVPlayerView, table: NSTableView? = nil) async throws {
        try await waitFor("The history preview did not become ready.", requiresFocus: true) {
            window.isKeyWindow && preview.player?.currentItem?.status == .readyToPlay
        }
        guard let player = preview.player, let end = player.currentItem?.duration, end.isNumeric else {
            try require(false, "The history preview had no playable duration.")
            return
        }
        let previousResponder = window.firstResponder
        let wasMuted = player.isMuted
        player.isMuted = true
        defer {
            player.pause()
            player.isMuted = wasMuted
            window.makeFirstResponder(previousResponder)
        }
        let focus: NSResponder = (table as NSResponder?) ?? window
        try require(window.makeFirstResponder(table) && window.firstResponder === focus,
                    "The history preview did not receive the intended keyboard focus.")
        func pressSpace(isRepeat: Bool = false) throws {
            window.sendEvent(try key(DesktopShortcut.space.key, in: window, keyCode: 49, isARepeat: isRepeat))
        }
        try pressSpace()
        try await waitFor("Space did not start the ready preview with \(type(of: focus)) focused.", requiresFocus: true) {
            player.rate > 0
        }
        try pressSpace(isRepeat: true)
        try require(player.rate > 0, "Holding Space toggled the history preview again.")
        try pressSpace()
        try require(player.rate == 0, "Space did not pause the history preview.")
        let reachedEnd = await player.seek(to: end, toleranceBefore: .zero, toleranceAfter: .zero)
        try require(reachedEnd, "The history preview did not seek to its end.")
        try pressSpace()
        try await waitFor("Space did not restart the ended history preview.", requiresFocus: true) {
            player.rate > 0 && player.currentTime().seconds < 1
        }
        try pressSpace()
        try require(player.rate == 0, "Space did not pause the restarted preview.")
    }

    private func verifyRecordingHistoryPane(_ media: PreviewMediaFrame, preview: NSView, in pane: NSView) throws {
        guard let footer = pane.subviews.compactMap({ $0 as? NSStackView }).first else {
            try require(false, "Recording History did not install its preview footer.")
            return
        }
        try require(preview.superview === pane && usesWindowBackground(pane)
                    && usesWindowBackground(preview) && usesWindowBackground(footer)
                    && pane.bounds.contains(footer.frame) && pane.bounds.contains(preview.frame)
                    && abs(preview.frame.minX - footer.frame.minX) < 1 && preview.frame.minY > footer.frame.maxY
                    && showsFittedOutline(media, in: preview),
                    "The fitted video and footer did not share a continuous window surface.")
        try require(media.layer?.cornerRadius == 12, "The fitted video did not keep its rounded corners.")
    }

    private func verifySidebarWindowBackground(_ window: NSWindow) throws {
        try require(window.isOpaque && window.hasShadow && window.backgroundColor == .windowBackgroundColor,
                    "\(window.title) did not use the standard window outline and background.")
    }

    private func verifyRecordingHistoryToolbar(_ window: NSWindow, toggle: NSButton, openVideo: NSButton) throws {
        guard let root = window.contentView, let title = window.toolbar?.items.compactMap({ $0.view as? NSTextField }).first else {
            try require(false, "Recording History did not install its centered toolbar title.")
            return
        }
        let titleFrame = title.convert(title.bounds, to: nil)
        let toggleFrame = toggle.convert(toggle.bounds, to: nil)
        let openFrame = openVideo.convert(openVideo.bounds, to: nil)
        let contentTop = root.convert(root.safeAreaRect, to: nil).maxY
        try require(window.titlebarSeparatorStyle == .none && title.stringValue == L10n.text("history.recording.title")
                    && toggle.window === window && openVideo.window === window && toggle.isEnabled && openVideo.isEnabled
                    && toggleFrame.maxX < titleFrame.minX && titleFrame.maxX < openFrame.minX
                    && abs(titleFrame.midY - toggleFrame.midY) < 5 && abs(titleFrame.midY - openFrame.midY) < 5
                    && titleFrame.midY > contentTop,
                    "Recording History did not keep both controls on the centered title row.")
        try require(!toggle.isBordered && toggle.image?.size == NSSize(width: 13, height: 11)
                    && toggleFrame.width >= 32 && toggleFrame.height >= 32
                    && toggle.accessibilityLabel() == L10n.text("history.recording.hideList"),
                    "The sidebar button did not preserve its compact icon and full target.")
    }

    private func verifyExportActionAlignment(_ table: NSTableView, rows: Range<Int>) throws {
        for index in rows {
            guard let row = table.view(atColumn: 0, row: index, makeIfNecessary: true) as? HistoryRow else {
                try require(false, "Export History did not lay out visible row \(index).")
                return
            }
            row.layoutSubtreeIfNeeded()
            guard let more = button("common.moreActions", in: row) else {
                try require(false, "Export History row \(index) is missing its action menu.")
                return
            }
            let inset = row.bounds.maxX - row.convert(more.bounds, from: more).maxX
            try require(abs(inset - 12) < 1, "Export History row \(index) has a \(inset)-point action inset instead of 12.")
        }
    }

    private func verifyHistoryScroller(in window: NSWindow, table: NSTableView) throws {
        guard let root = window.contentView, let scroll = table.enclosingScrollView,
              let scroller = scroll.verticalScroller else {
            try require(false, "\(window.title) did not install a vertical scroller.")
            return
        }
        let originalFrame = window.frame
        let originalStyle = scroll.scrollerStyle
        defer {
            scroll.scrollerStyle = originalStyle
            window.setFrame(originalFrame, display: true)
        }
        for width in [originalFrame.width, window.minSize.width] {
            var frame = originalFrame
            frame.size.width = width
            window.setFrame(frame, display: true)
            for style in [NSScroller.Style.overlay, .legacy] {
                scroll.scrollerStyle = style
                root.layoutSubtreeIfNeeded()
                let smallWidth = NSScroller.scrollerWidth(for: .small, scrollerStyle: style)
                try require(scroller.controlSize == .small && abs(scroller.frame.width - smallWidth) < 1,
                            "\(window.title) did not use the system's small vertical scroller size.")
                for row in [0, table.numberOfRows - 1] {
                    table.scrollRowToVisible(row)
                    guard let card = table.view(atColumn: 0, row: row, makeIfNecessary: true) else {
                        try require(false, "\(window.title) did not lay out a visible card.")
                        return
                    }
                    let cardFrame = root.convert(card.bounds, from: card)
                    let track = root.convert(scroller.bounds, from: scroller)
                    let left = cardFrame.minX - root.bounds.minX
                    let right = root.bounds.maxX - cardFrame.maxX
                    try require(abs(track.maxX - root.bounds.maxX) < 1 && track.minX - cardFrame.maxX >= 4,
                                "\(window.title) did not keep the scrollbar in its own space at the window edge.")
                    try require(abs(left - right) < 1, "\(window.title) card margins differ: \(left) and \(right).")
                }
            }
        }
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
        guard let preview = descendant(VideoPreview.self, in: root), let player = preview.playerLayer.player else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The editor preview has no player."
            ])
        }
        try verifyEditorTitlebar(in: window, root: root, preview: preview, timeline: timeline)
        try await waitFor("The editor did not load the source duration.") { timeline.selection.duration > 6 }
        try verifyTimelineAppearance(in: window, root: root, timeline: timeline)
        try await verifyClickToSeek(in: root, timeline: timeline)
        try verifyTimelinePointers(timeline)
        try await verifyFilmstripZoom(timeline)
        let controls = timeline.accessibilityChildren()?.compactMap { $0 as? NSView } ?? []
        try require(controls.count == 3, "The playhead and trim handles are not individually accessible.")
        controls[0].setAccessibilityValue(4.0)
        try await waitFor("The editor did not settle at the starting playhead.") {
            abs(player.currentTime().seconds - 4) < 0.001
        }
        button("editor.playSelection", in: root)?.performClick(nil)
        try await waitFor("Playback must be running before testing a trim interruption.", requiresFocus: true) { player.rate != 0 }
        let initialPlayhead = timeline.position
        let library = RecordingLibrary.shared
        let entry = try library.register(fixture)
        let original = library.settings(entry.id)

        // Press one point past the visible handle, inside the larger drag target.
        let gripOffset: CGFloat = 11
        timeline.mouseDown(with: try mouse(.leftMouseDown, at: 0, xOffset: -gripOffset, in: timeline))
        try require(window.firstResponder === timeline, "Clicking the trim handle did not focus the timeline.")
        timeline.mouseDragged(with: try mouse(.leftMouseDragged, at: 1.5, xOffset: -gripOffset, in: timeline))
        try await waitFor("The source preview did not follow the left trim during the drag.", requiresFocus: true) {
            abs(player.currentTime().seconds - 1.5) < 0.001 && player.rate == 0
        }
        timeline.mouseDragged(with: try mouse(.leftMouseDragged, at: 1.75, xOffset: -gripOffset, in: timeline))
        timeline.mouseDragged(with: try mouse(.leftMouseDragged, at: 2, xOffset: -gripOffset, in: timeline))
        try require(abs(timeline.start - 2) < 0.001 && library.settings(entry.id) == original,
                    "Dragging the trim start did not preview the range independently of the saved edit.")
        try await waitFor("The preview did not catch up to the latest left trim position.", requiresFocus: true) {
            abs(player.currentTime().seconds - 2) < 0.001
        }
        try require(timeline.position == initialPlayhead, "Dragging the left handle moved the playhead.")
        timeline.mouseUp(with: try mouse(.leftMouseUp, at: 2, xOffset: -gripOffset, in: timeline))
        try require(abs(library.settings(entry.id).start - 2) < 0.001,
                    "Releasing the trim start did not save the new range.")
        try await waitFor("Releasing the left handle did not restore the preview at the playhead.") {
            abs(player.currentTime().seconds - initialPlayhead) < 0.001
        }
        try await Task.sleep(for: .milliseconds(180))
        try require(timeline.position == initialPlayhead && player.rate == 0,
                    "Releasing the left handle restarted playback or moved an in-range playhead.")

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
        try await waitFor("The source preview did not follow the right trim during the drag.", requiresFocus: true) {
            abs(player.currentTime().seconds - 5) < 0.001 && player.rate == 0
        }
        timeline.mouseUp(with: try mouse(.leftMouseUp, at: 5, xOffset: gripOffset, in: timeline))
        try require(library.settings(entry.id).end == timeline.end,
                    "Releasing the trim end did not save the new range.")
        try require(timeline.position == timeline.start, "The excluded playhead did not return to the new in point.")
        try await waitFor("The editor preview did not follow the playhead to the new in point.") {
            abs(player.currentTime().seconds - timeline.start) < 0.001 && player.rate == 0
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
        print("PASS both trim handles preview their frame during drag, then stay paused at the valid playhead after release")
        try await verifyGIFSize(in: window, root: root, timeline: timeline, end: controls[2])
    }

    private func verifyEditorTitlebar(in window: NSWindow, root: NSView,
                                      preview: VideoPreview, timeline: EditorTimeline) throws {
        guard let playback = descendant(EditorTimelineToolbar.self, in: root) else {
            try require(false, "The editor playback controls are unavailable.")
            return
        }
        root.superview?.layoutSubtreeIfNeeded()
        let previewTop = preview.convert(preview.bounds, to: nil).maxY
        let titlebarHeight = window.frame.height - previewTop
        try require(titlebarHeight <= 48 && window.titlebarAppearsTransparent && window.titlebarSeparatorStyle == .none,
                    "The editor titlebar should fit in one row without a separator (\(titlebarHeight) pt).")
        try require(window.styleMask.contains(.titled) && abs(previewTop - window.contentLayoutRect.maxY) < 1,
                    "The editor preview should lay out below its system titlebar.")
        guard let frame = root.superview,
              let title = descendant(NSTextField.self, in: frame, where: { $0.stringValue == window.title && !$0.isHiddenOrHasHiddenAncestor }) else {
            try require(false, "The editor title label is unavailable.")
            return
        }
        let titleCenter = title.convert(title.bounds, to: nil).midX
        try require(abs(titleCenter - window.frame.width / 2) < 1,
                    "The editor filename should be centered in its titlebar (\(titleCenter) vs \(window.frame.width / 2) pt).")
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let windowButtons = buttons.compactMap { window.standardWindowButton($0) }
        try require(windowButtons.count == buttons.count, "The editor is missing its window buttons.")
        let targets: [NSView?] = [nil, preview, playback, timeline]
        for target in targets {
            if let target {
                let point = NSPoint(x: target.bounds.midX, y: target.bounds.midY)
                window.sendEvent(try mouse(.mouseMoved, at: point, in: target))
            }
            try require(!title.isHiddenOrHasHiddenAncestor && window.title == fixture.lastPathComponent
                        && windowButtons.allSatisfy { !$0.isHiddenOrHasHiddenAncestor },
                        "The editor title and standard window buttons should stay visible as the pointer moves.")
        }
        print("PASS the single-row editor titlebar stays centered and visible without a separator")
    }

    private func verifyTimelineAppearance(in window: NSWindow, root: NSView, timeline: EditorTimeline) throws {
        guard let toolbar = descendant(EditorTimelineToolbar.self, in: root), let lane = timeline.superview,
              let rangeLabel = descendant(NSTextField.self, in: toolbar, where: { $0.stringValue.contains(" – ") }) else {
            try require(false, "The timeline toolbar, lane, or range label is missing.")
            return
        }
        try require(rangeLabel.textColor == EditorTimelinePalette.rulerLabels,
                    "The trim range and ruler labels use different colors.")
        func countSeparators(in view: NSView) -> Int {
            let own = (view as? NSBox)?.boxType == .separator ? 1 : 0
            return own + view.subviews.map { countSeparators(in: $0) }.reduce(0, +)
        }
        try require(countSeparators(in: lane) == 1,
                    "An extra divider is visible outside the trim group.")
        root.layoutSubtreeIfNeeded()
        try require(abs(toolbar.frame.minY - timeline.frame.maxY) < 0.5,
                    "The triangle playhead does not start at the top edge of the timeline band.")
        let previousAppearance = window.appearance
        let previousPosition = timeline.position
        defer {
            window.appearance = previousAppearance
            timeline.updatePlayback(to: previousPosition, follow: false)
        }
        timeline.updatePlayback(to: timeline.selection.duration * 0.43, follow: false)
        window.appearance = NSAppearance(named: .aqua)
        let lightToolbar = toolbar.layer?.backgroundColor
        let lightLane = lane.layer?.backgroundColor
        try verifyRulerAndPlayhead(in: timeline)
        window.appearance = NSAppearance(named: .darkAqua)
        let darkToolbar = toolbar.layer?.backgroundColor
        let darkLane = lane.layer?.backgroundColor
        try verifyRulerAndPlayhead(in: timeline)
        try require(lightToolbar != nil && lightLane != nil && darkToolbar != nil && darkLane != nil
                    && lightToolbar != lightLane && darkToolbar != darkLane
                    && lightToolbar != darkToolbar && lightLane != darkLane,
                    "The toolbar and ruler lane did not use distinct colors in both appearances.")
        print("PASS compact timeline ruler, ticks close to the filmstrip, and a continuous top-aligned playhead in both appearances")
    }

    private func verifyRulerAndPlayhead(in timeline: EditorTimeline) throws {
        guard let bitmap = timeline.bitmapImageRepForCachingDisplay(in: timeline.bounds),
              let filmstrip = (timeline.accessibilityChildren()?.first as? NSView)?.frame else {
            try require(false, "Could not read the drawn timeline.")
            return
        }
        let rulerHeight = timeline.bounds.maxY - filmstrip.maxY
        try require((21...25).contains(rulerHeight) && abs(filmstrip.height - 40) < 0.5,
                    "The timeline ruler leaves too much space above the original filmstrip.")
        timeline.cacheDisplay(in: timeline.bounds, to: bitmap)
        let scaleX = CGFloat(bitmap.pixelsWide) / timeline.bounds.width
        let scaleY = CGFloat(bitmap.pixelsHigh) / timeline.bounds.height
        let tickX = timeline.location(of: 0)
        let tickY = Int((rulerHeight - 7) * scaleY)
        guard let tick = bitmap.colorAt(x: Int((tickX + 0.5) * scaleX), y: tickY)?.usingColorSpace(.deviceRGB),
              let gutter = bitmap.colorAt(x: Int((tickX - 3) * scaleX), y: tickY)?.usingColorSpace(.deviceRGB) else {
            try require(false, "Could not read the time tick and its gutter.")
            return
        }
        try require(tick.alphaComponent > gutter.alphaComponent + 0.2 || abs(tick.redComponent - gutter.redComponent) > 0.1,
                    "The time tick is still too far above the thumbnail strip.")
        let x = Int(timeline.location(of: timeline.position) * scaleX)
        let playheadSamples: [CGFloat] = [2, 9, rulerHeight + 18]
        let white = playheadSamples.allSatisfy { distanceFromTop in
            let y = Int(distanceFromTop * scaleY)
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
            return color.alphaComponent > 0.95 && min(color.redComponent, color.greenComponent, color.blueComponent) > 0.94
        }
        try require(white, "The playhead marker and its stem did not form a continuous white shape.")
    }

    private func verifyGIFSize(in window: NSWindow, root: NSView, timeline: EditorTimeline, end: NSView) async throws {
        func popup(_ key: String) -> NSPopUpButton? {
            descendant(NSPopUpButton.self, in: root) { $0.accessibilityLabel() == L10n.text(key) }
        }
        func select(_ item: String, in picker: NSPopUpButton) throws {
            picker.selectItem(withTitle: item)
            try require(picker.titleOfSelectedItem == item && (picker.action.map {
                NSApp.sendAction($0, to: picker.target, from: picker)
            } ?? false), "Could not select \(item) in the editor.")
        }
        func visibleSize() -> NSTextField? {
            descendant(NSTextField.self, in: root) {
                $0.accessibilityIdentifier() == "kap2.editor.gifFileSize" && !$0.isHidden && !$0.stringValue.isEmpty
            }
        }
        guard let format = popup("export.format"), let destination = popup("export.destination"),
              let scale = popup("export.scale") else {
            try require(false, "The editor's format, destination, or size picker is missing.")
            return
        }
        let originalEnd = timeline.end
        let originalScale = scale.titleOfSelectedItem ?? "100%"
        defer {
            try? select(VideoExport.mp4.title, in: format)
            try? select(originalScale, in: scale)
            end.setAccessibilityValue(originalEnd)
        }
        try select("25%", in: scale)
        end.setAccessibilityValue(timeline.selection.duration)
        try select(VideoExport.gif.title, in: format)
        try await Task.sleep(for: .milliseconds(350))
        try require(visibleSize() == nil, "The editor displayed a trial size for a long GIF.")
        end.setAccessibilityValue(timeline.start + 2)
        try require(visibleSize() == nil, "The editor displayed a size before the short GIF completed.")
        try await waitFor("The short GIF never displayed its completed size.") { visibleSize() != nil }
        try select(VideoExport.mp4.title, in: format)
        try require(visibleSize() == nil, "A different format kept the previous GIF size.")
        try select(VideoExport.gif.title, in: format)
        try await waitFor("The GIF size did not return after switching the format back.") { visibleSize() != nil }
        try select("10%", in: scale)
        try require(visibleSize() == nil, "Changing output dimensions kept the previous GIF size.")
        try await waitFor("The editor did not measure the GIF at its new dimensions.") { visibleSize() != nil }

        let originalFrame = window.frame
        window.setFrame(NSRect(x: originalFrame.minX, y: originalFrame.minY,
                               width: window.minSize.width, height: originalFrame.height), display: true)
        root.layoutSubtreeIfNeeded()
        let measured = visibleSize()
        let labelRect = measured.map { root.convert($0.bounds, from: $0) } ?? .zero
        let formatRect = root.convert(format.bounds, from: format)
        let destinationRect = root.convert(destination.bounds, from: destination)
        window.setFrame(originalFrame, display: true)
        root.layoutSubtreeIfNeeded()
        try require(!labelRect.isEmpty && formatRect.maxX <= labelRect.minX && labelRect.maxX <= destinationRect.minX,
                    "The GIF size did not fit to the right of the format picker at minimum width.")

        let directory = fixture.deletingLastPathComponent().appending(path: "gif-size-exports", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let settings = SettingsStore.shared
        let previousFolder = settings.current.exportFolderPath
        try settings.update { $0.exportFolderPath = directory.path }
        defer { try? settings.update { $0.exportFolderPath = previousFolder } }
        let output = directory.appending(path: "fixture-edited.gif")
        let displayed = measured?.stringValue
        try require(window.performKeyEquivalent(with: key("\r", in: window, flags: .command)),
                    "The measured GIF did not start conversion.")
        try await waitFor("The measured GIF did not publish a result.") {
            ExportHistory.shared.entries.contains { $0.output == output && $0.status == .completed }
        }
        let size = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let actual = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        try require(size > 0 && displayed == actual, "The editor's displayed size differed from the exported GIF.")
        if let result = NSApp.windows.first(where: { $0.title == output.lastPathComponent && $0.isVisible }),
           let resultRoot = result.contentView {
            try require(descendant(NSTextField.self, in: resultRoot) { $0.stringValue == actual && !$0.isHidden } != nil,
                        "The export result did not display the actual file size.")
            result.close()
        } else { try require(false, "The GIF export result window did not open.") }
        window.makeKeyAndOrderFront(nil)
        print("PASS short GIF size appears beside the format only when ready, clears after edits, and matches the published result")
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
              let zoomOut = button("editor.timeline.zoomOut", in: root),
              let zoomIn = button("editor.timeline.zoomIn", in: root),
              let play = button("editor.playSelection", in: root) else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The timeline editing tools are missing."
            ])
        }
        root.layoutSubtreeIfNeeded()
        let editingFrame = root.convert(undo.bounds, from: undo).union(root.convert(trimRight.bounds, from: trimRight))
        try require(abs(editingFrame.midX - root.bounds.midX) < 14
                    && root.convert(play.bounds, from: play).maxX < editingFrame.minX
                    && editingFrame.maxX < root.convert(zoomOut.bounds, from: zoomOut).minX,
                    "The wide toolbar did not place editing between playback and zoom.")
        let originalFrame = window.frame
        window.setFrame(NSRect(x: originalFrame.minX, y: originalFrame.minY,
                               width: window.minSize.width, height: originalFrame.height), display: true)
        root.layoutSubtreeIfNeeded()
        let frames = [play, undo, redo, trimLeft, trimRight, zoomOut, zoomIn].map { root.convert($0.bounds, from: $0) }
        let fits = frames.enumerated().allSatisfy { index, frame in
            root.bounds.contains(frame) && frame.width >= 20
                && frames.dropFirst(index + 1).allSatisfy { !frame.intersects($0) }
        }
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
            (NSPoint(x: timeline.location(of: playhead), y: timeline.bounds.maxY - 2), [], .openHand),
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
        let picker = RegionPicker(initial: .display(display, rect), recentAreas: [(display, rect)]) { _, recordingOverlay in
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
        try verifyAreaRatioMenu()

        picker.finish(.display(display, rect))
        guard let overlay, let shade = view.subviews.first?.subviews.first else {
            try require(false, "The recording mask did not appear.")
            return
        }
        try await verifyCountdownShade(overlay: overlay, shade: shade, region: .display(display, rect))
        try require(view.window?.ignoresMouseEvents == true && !NSApp.windows.contains {
            $0.isVisible && $0.title == L10n.text("recording.stop")
        }, "The recording selection should pass through clicks and leave the upper corner clear.")
        print("PASS the recording mask stays click-through without a floating stop button")
    }

    private func verifyAreaRatioMenu() throws {
        guard let toolbar = NSApp.windows.first(where: { $0.title == L10n.text("recording.toolbar") && $0.isVisible }),
              let content = toolbar.contentView,
              let options = button("area.options", in: content) else {
            try require(false, "The recording toolbar did not show the area options.")
            return
        }
        options.performClick(nil)
        func popup(_ key: String) -> NSPopUpButton? {
            descendant(NSPopUpButton.self, in: content, where: { $0.accessibilityLabel() == L10n.text(key) })
        }
        guard let ratios = popup("area.aspectRatio"), let menu = ratios.menu,
              let recent = descendant(NSPopUpButton.self, in: content, where: { $0.pullsDown }),
              let width = descendant(NSTextField.self, in: content, where: { $0.accessibilityLabel() == L10n.text("area.width") }),
              let height = descendant(NSTextField.self, in: content, where: { $0.accessibilityLabel() == L10n.text("area.height") }) else {
            try require(false, "The area options did not show the ratio menu and dimensions.")
            return
        }
        try require(menu.items.count == 6 && menu.items.allSatisfy { $0.image != nil }
                    && ratios.title == L10n.text("area.freeform"),
                    "The ratio menu did not show all six choices with a compact freeform title.")
        menu.performActionForItem(at: 4)
        let selectedRatio = width.doubleValue / height.doubleValue
        try require(ratios.indexOfSelectedItem == 4 && ratios.title == "9:16"
                    && abs(selectedRatio - 9.0 / 16.0) < 0.02,
                    "Choosing the story ratio did not reshape the area or update the button title.")
        recent.menu?.performActionForItem(at: 1)
        try require(ratios.indexOfSelectedItem == 0 && ratios.title == L10n.text("area.freeform"),
                    "Restoring a recent area did not restore the freeform ratio title.")
        print("PASS recording area ratios display shapes and compact titles, resize the selection, and reset when restoring a recent area")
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
        let plain = RecordingCountdown(region: region, pauseShortcut: nil, stopShortcut: nil) {}
        let stopOnly = RecordingCountdown(region: region, pauseShortcut: nil, stopShortcut: .standard) {}
        let countdown = RecordingCountdown(region: region, pauseShortcut: RecordingShortcut(code: "F20"),
                                           stopShortcut: .standard) {}
        guard let content = countdown.contentView, let stopContent = stopOnly.contentView,
              let strip = content.subviews.last as? NSStackView,
              let grid = descendant(NSGridView.self, in: strip), grid.numberOfRows == 2, grid.numberOfColumns == 2,
              let pauseKey = grid.cell(atColumnIndex: 0, rowIndex: 0).contentView,
              let stopKey = grid.cell(atColumnIndex: 0, rowIndex: 1).contentView,
              let pauseLabel = grid.cell(atColumnIndex: 1, rowIndex: 0).contentView,
              let stopLabel = grid.cell(atColumnIndex: 1, rowIndex: 1).contentView,
              let number = descendant(NSTextField.self, in: content, where: {
                  $0.accessibilityHelp() == L10n.text("recording.countdown.esc")
              }), let badge = number.superview else {
            try require(false, "The countdown did not build its number and shortcut strip.")
            return
        }
        func hasLabel(_ label: String, in view: NSView) -> Bool {
            descendant(NSTextField.self, in: view) { $0.stringValue == label } != nil
        }
        try require(plain.contentView?.subviews.count == 1
                    && descendant(NSGridView.self, in: stopContent)?.numberOfRows == 1
                    && hasLabel("⌥⇧R", in: stopContent)
                    && !hasLabel(L10n.text("recording.countdown.pauseResume"), in: stopContent)
                    && hasLabel("⌥⇧R", in: strip) && hasLabel("F20", in: strip),
                    "The countdown should show the supplied shortcuts and omit unset ones.")
        content.layoutSubtreeIfNeeded()
        try require(!pauseKey.frame.isEmpty && pauseKey.frame.width == stopKey.frame.width
                    && pauseKey.frame.minX == stopKey.frame.minX && pauseLabel.frame.minX == stopLabel.frame.minX
                    && pauseLabel.frame.minY > stopLabel.frame.maxY,
                    "The countdown should align keycaps and descriptions in two separate rows.")
        let badgeFrame = countdown.convertToScreen(content.convert(badge.frame, to: nil))
        let stripFrame = countdown.convertToScreen(content.convert(strip.frame, to: nil))
        try require(badgeFrame == plain.frame && abs(stripFrame.midX - badgeFrame.midX) <= 0.5
                    && stripFrame.maxY == badgeFrame.minY - 8 && countdown.ignoresMouseEvents,
                    "The strip should sit below the centered number and let clicks through.")
        print("PASS the countdown shows aligned shortcut rows below the stationary number")

        let initialOpacity = shade.alphaValue
        var fadeNumber: String?
        var fadeDuration: TimeInterval?
        let task = Task { @MainActor in
            await countdown.wait { duration in
                fadeNumber = number.stringValue
                fadeDuration = duration
                overlay.lightenMask(over: duration)
            }
        }
        defer { task.cancel() }

        try await waitFor("The countdown did not advance to 2.") { number.stringValue == "2" }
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
        try require(completed && !countdown.isVisible && abs(shade.alphaValue - 0.10) < 0.001,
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
        var recordingOverlay: RecordingSelectionOverlay?
        let picker = RegionPicker(initial: nil, recentAreas: []) { region, overlay in
            selection = region
            recordingOverlay = overlay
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
            recordingOverlay?.close()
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
        guard case let .display(display, nil)? = selection else {
            try require(false, "The window lookup overwrote the selected full-screen recording mode.")
            return
        }
        print("PASS a late window lookup cannot override full-screen selection")

        guard let window = NSApp.windows.first(where: {
            $0.isVisible && $0.title == L10n.text("area.recording") && $0.screen?.captureDisplayID == display
        }) else {
            try require(false, "Full-screen selection did not retain the window used for capture exclusion.")
            return
        }
        try require(window.ignoresMouseEvents && window.contentView?.isHidden == true && !NSApp.windows.contains {
            $0.isVisible && $0.title == L10n.text("recording.stop")
        }, "The full-screen selection should show no overlay content or floating stop control.")
        if RecordingPermission.screen.isGranted {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            try require(content.windows.contains { $0.windowID == CGWindowID(window.windowNumber) },
                        "ScreenCaptureKit could not see the transparent full-screen window.")
        }
        print("PASS full-screen selection keeps only a transparent capture-exclusion window")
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

    private func key(_ character: String, in window: NSWindow, flags: NSEvent.ModifierFlags = [],
                     keyCode: UInt16 = 0, isARepeat: Bool = false) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: isARepeat, keyCode: keyCode) else {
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
        guard args.count == 4, Bundle.main.bundleURL.pathExtension == "app" else {
            fatalError("Run the window check from its temporary app bundle.")
        }
        let home = URL(filePath: args[1]).resolvingSymlinksInPath().path + "/"
        guard [URL.applicationSupportDirectory, URL.moviesDirectory, URL.cachesDirectory].allSatisfy({
            $0.resolvingSymlinksInPath().path.hasPrefix(home)
        }) else {
            fatalError("The window check requires an isolated history and recording directory.")
        }
        let delegate = WindowFlowCheck(fixture: URL(filePath: args[2]).resolvingSymlinksInPath(),
                                       portraitFixture: URL(filePath: args[3]))
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
