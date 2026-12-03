import AppKit

@MainActor
private final class WindowFlowCheck: NSObject, NSApplicationDelegate {
    private let fixture: URL
    private let previousApp = NSWorkspace.shared.frontmostApplication
    private var reopenCount = 0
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
                finish(1)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        let checkingMinimizedEditor = expectedMinimizedEditor?.isMiniaturized == true
        if checkingMinimizedEditor { sawMinimizedReopen = hasVisibleWindows }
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
        try await reopen(background: true)
        try require(!NSApp.isActive && !captureWindowVisible && Recorder.shared.canStartAutomation,
                    "A background reopen started the capture interface.")
        print("PASS background reopen keeps the capture windows closed")

        let screenAccess = RecordingPermission.screen.isGranted
        try await reopen()
        try await waitFor("A foreground reopen did not show a capture window.") { self.captureWindowVisible }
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

        try await reopen()
        try require(editor === openedEditor && !captureWindowVisible,
                    "Reopening over the visible editor changed the active window flow.")
        print("PASS reopening over the editor keeps the editor open")

        try await verifyMinimizedEditor(openedEditor)
        openedEditor.close()
        try await verifyPendingWindowRestore()
        try await verifyDismissedWindowRestore()
    }

    private func verifyMinimizedEditor(_ window: NSWindow) async throws {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try await waitFor("The editor did not reach the foreground before minimization.") {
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
        try await waitFor("The native reopen handler did not restore the same minimized editor.") {
            !window.isMiniaturized && self.editor === window && !self.captureWindowVisible
        }
        print("PASS the native handler restores the minimized editor on a Launch Services reopen")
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
              let record = button("recording.record", in: content),
              let fullScreen = button("recording.fullScreen", in: content) else {
            throw NSError(domain: "Kap2WindowCheck", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The recording toolbar did not appear while the window lookup was pending.",
            ])
        }
        try require(!record.isEnabled, "A window recording was available before its target was restored.")

        fullScreen.performClick(nil)
        try require(record.isEnabled, "Switching to full screen did not enable recording.")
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
        if let button = view as? NSButton, button.toolTip == L10n.text(title) { return button }
        for subview in view.subviews {
            if let button = button(title, in: subview) { return button }
        }
        return nil
    }

    private func reopen(background: Bool = false) async throws {
        let previous = reopenCount
        try open(background ? ["-g"] : [])
        try await waitFor("Launch Services did not deliver a reopen event.") { self.reopenCount > previous }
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

    private func waitFor(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), .now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try require(condition(), message)
    }

    private func finish(_ status: Int32) -> Never {
        Recorder.shared.dismissPicker()
        NSApp.windows.forEach { $0.close() }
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
