import AppKit
import AVFoundation
import ScreenCaptureKit
import OSLog

@_cdecl("kap2_set_quit_callback")
@MainActor
func kap2SetQuitCallback(_ callback: @escaping @convention(c) () -> Void) {
    Recorder.shared.requestExit = callback
}

private let audioPreferencesKey = "recordingAudioSources"
@MainActor private var audioPreferencesChanged: (@convention(c) (Int32) -> Void)?

@_cdecl("kap2_audio_preferences")
func kap2AudioPreferences() -> Int32 {
    Int32(clamping: UserDefaults.standard.integer(forKey: audioPreferencesKey))
}

@_cdecl("kap2_set_audio_preferences")
@MainActor
func kap2SetAudioPreferences(_ sources: Int32) {
    let value = sources & 3
    UserDefaults.standard.set(Int(value), forKey: audioPreferencesKey)
    audioPreferencesChanged?(value)
}

@_cdecl("kap2_set_audio_preferences_callback")
@MainActor
func kap2SetAudioPreferencesCallback(_ callback: @escaping @convention(c) (Int32) -> Void) {
    audioPreferencesChanged = callback
}

@_cdecl("kap2_choose_video")
@MainActor
func kap2ChooseVideo() {
    Recorder.shared.chooseVideo()
}

@_cdecl("kap2_show_history")
@MainActor
func kap2ShowHistory() {
    Recorder.shared.showHistory()
}

@_cdecl("kap2_import_recordings")
@MainActor
func kap2ImportRecordings(_ encoded: UnsafePointer<CChar>?) {
    guard let encoded, let data = String(cString: encoded).data(using: .utf8),
          let paths = try? JSONDecoder().decode([String].self, from: data) else { return }
    Recorder.shared.importRecordings(paths.map { URL(filePath: $0) })
}

@_cdecl("kap2_initialize_recovery")
@MainActor
func kap2InitializeRecovery() {
    Recorder.shared.initializeRecovery()
    Recorder.shared.resumeScreenPermissionRequest()
}

@_cdecl("kap2_show_recovery")
@MainActor
func kap2ShowRecovery() { Recorder.shared.showRecovery() }

@_cdecl("kap2_can_quit")
@MainActor
func kap2CanQuit() -> Bool {
    Recorder.shared.canQuit()
}

@_cdecl("kap2_reopen_editor")
@MainActor
func kap2ReopenEditor() -> Bool {
    Recorder.shared.reopenEditor()
}

@_cdecl("kap2_restore_menu_bar_mode_if_idle")
@MainActor
func kap2RestoreMenuBarModeIfIdle() {
    guard NSApp.activationPolicy() == .regular else { return }
    // Wait for the window to leave the screen before checking for other open windows.
    DispatchQueue.main.async {
        guard NSApp.activationPolicy() == .regular, NSApp.modalWindow == nil else { return }
        let hasOpenWindow = NSApp.windows.contains { window in
            window.isMiniaturized || (window.isVisible && window.canBecomeMain)
        }
        if !hasOpenWindow { NSApp.setActivationPolicy(.accessory) }
    }
}

@MainActor
final class Recorder {
    static let shared = Recorder()

    var requestExit: (() -> Void)?

    private lazy var editor: Editor = {
        let editor = Editor()
        editor.onImport = { [weak self] urls in self?.importRecordings(urls) }
        return editor
    }()
    private lazy var history = LibraryWindow { [weak self] url in self?.editor.showRecording(url) }
    let recordings = RecordingService()
    private var recovery: RecordingRecovery { recordings.recovery }
    private var recordingOverlay: RecordingSelectionOverlay?
    var canStartAutomation: Bool {
        recordings.active == nil && !recovery.isSaving && picker == nil && mediaPicker == nil &&
            preparation == nil && !quitWhenSaved
    }
    private lazy var recoveryWindow = RecoveryWindow(recovery: recovery,
        onOpen: { [weak self] url in self?.editor.showRecording(url) },
        onStop: { [weak self] in self?.stop() },
        onQuit: { [weak self] in self?.quitForRecovery() })
    private var recoveryInitialized = false
    private var forceRecoveryQuit = false
    private var discardHistoryOnQuit = false
    private var confirmingDiscard = false
    private var picker: RegionPicker?
    private var mediaPicker: MediaSourcePicker?
    private let recent = RecentCaptureTarget()
    private var preparation: Task<Void, Never>?
    private var countdown: RecordingCountdown?
    private var committingSelection = false
    private var quitWhenSaved = false

    private var recordingsDirectory: URL { recordings.recordingsDirectory }

    func toggleMenuRecording(option: Bool = false, shortcut: Bool = false) {
        captureLog.info("action=menu-toggle")
        if countdown != nil { stop(); return }
        switch recordings.active?.phase {
        case .paused where !shortcut, .recording where option:
            togglePause()
        case nil where !recovery.isSaving:
            chooseRegion()
        default:
            stop()
        }
    }

    func chooseRegion() {
        if let picker { picker.focus(); return }
        if let mediaPicker { mediaPicker.present(); return }
        guard recordings.active == nil, !recovery.isSaving, preparation == nil, !quitWhenSaved else { return }
        preparation = Task {
            defer { preparation = nil; publishState() }
            await preparePicker()
        }
        publishState()
    }

    func chooseMedia(_ mode: MediaCaptureMode) {
        if let mediaPicker, mediaPicker.mode == mode { mediaPicker.present(); return }
        guard recordings.active == nil, !recovery.isSaving, preparation == nil, !quitWhenSaved else { return }
        picker?.finish(nil)
        mediaPicker?.close()
        let chooser = MediaSourcePicker(mode: mode) { [weak self] target in
            guard let self else { return }
            self.mediaPicker = nil
            if let target { self.confirmMedia(target) }
            else { self.publishState() }
        }
        mediaPicker = chooser
        chooser.present()
        publishState()
    }

    private func preparePicker() async {
        if !RecordingPermission.screen.isGranted {
            let isAppBundle = Bundle.main.bundleURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame
            if isAppBundle || !CGRequestScreenCaptureAccess() {
                guard await PermissionHelpPanel.requestAccess(to: .screen) else { return }
            }
        }
        guard !Task.isCancelled else { return }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            if !Task.isCancelled { showAlert("Could not list recording sources", detail: error.localizedDescription) }
            return
        }
        guard !Task.isCancelled, !recovery.isSaving else { return }
        let initial = recent.target?.resolve(in: content, requireSameTitle: true)
        let picker = RegionPicker(initial: initial, recentAreas: recent.availableAreas(in: content)) { [weak self] region, overlay in
            guard let self else { overlay?.close(); return }
            self.picker = nil
            guard let region else { self.publishState(); return }
            guard let target = CaptureTarget(selection: region, in: content) else {
                overlay?.close()
                self.publishState()
                self.showAlert("Recording target unavailable", detail: "Please select an available display or window.")
                return
            }
            self.confirmCapture(target, region: region, overlay: overlay)
        }
        self.picker = picker
        NSApp.activate(ignoringOtherApps: true)
        picker.show()
    }

    private func confirmCapture(_ target: CaptureTarget, region: CaptureRegion, overlay: RecordingSelectionOverlay?) {
        committingSelection = true
        preparation = Task {
            var pendingOverlay = overlay
            defer {
                pendingOverlay?.close()
                preparation = nil
                committingSelection = false
                publishState()
            }
            var audio = AudioSources(rawValue: kap2AudioPreferences())
            if audio.contains(.microphone) {
                let granted = await Self.authorize(.audio)
                guard !Task.isCancelled else { return }
                if !granted {
                    guard showPermissionHelp(.microphone) else { return }
                    audio.remove(.microphone)
                    kap2SetAudioPreferences(audio.rawValue)
                }
            }
            guard await waitForCountdown(region: region) else { return }
            start(.screen(target, audio), overlay: pendingOverlay)
            pendingOverlay = nil
        }
        publishState()
    }

    private func confirmMedia(_ selected: MediaCaptureTarget) {
        committingSelection = true
        preparation = Task {
            defer { preparation = nil; committingSelection = false; publishState() }
            let videoGranted = await Self.authorize(.video)
            guard !Task.isCancelled else { return }
            guard videoGranted else { _ = showPermissionHelp(.camera); return }
            var target = selected
            if target.microphoneID != nil {
                let audioGranted = await Self.authorize(.audio)
                guard !Task.isCancelled else { return }
                if !audioGranted {
                    guard showPermissionHelp(.microphone) else { return }
                    target.microphoneID = nil
                }
            }
            guard await waitForCountdown() else { return }
            start(.media(target))
        }
        publishState()
    }

    private func waitForCountdown(region: CaptureRegion? = nil) async -> Bool {
        guard !Task.isCancelled, !recovery.isSaving else { return false }
        guard AppOptions.shared.recordingCountdown else { return true }
        let panel = RecordingCountdown(region: region) { [weak self] in self?.cancelPreparation() }
        countdown = panel
        defer { countdown = nil }
        publishState()
        let completed = await panel.wait()
        return completed && !Task.isCancelled && !recovery.isSaving
    }

    private static func authorize(_ type: AVMediaType) async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: type)
        return status == .notDetermined ? await AVCaptureDevice.requestAccess(for: type) : status == .authorized
    }

    private func start(_ source: RecordingSource, overlay: RecordingSelectionOverlay? = nil) {
        do {
            try recordings.start(source)
            recordingOverlay = overlay
        } catch {
            overlay?.close()
            showAlert("Could not protect recording", detail: error.localizedDescription)
            publishState()
        }
    }

    func afterMenuTracking(_ action: @escaping @MainActor @Sendable () -> Void) {
        // AppKit tracks a menu in a nested run loop. Capture transitions wait for it to close.
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated { action() }
        }
    }

    func togglePause() { recordings.togglePause() }

    func stop() {
        guard let session = recordings.active else {
            if recovery.isSaving { showRecovery() }
            else if let picker { picker.finish(nil) }
            else if let mediaPicker { mediaPicker.close() }
            else { cancelPreparation() }
            return
        }
        if session.phase == .stopping || session.phase == .failed {
            showRecovery()
            return
        }
        recordings.stop(session.id)
    }

    func discardRecording() {
        guard let session = recordings.active, session.phase == .recording || session.phase == .paused,
              !confirmingDiscard else { return }
        confirmingDiscard = true
        defer { confirmingDiscard = false }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard this recording?"
        alert.informativeText = "The current recording and its segments will be moved to the Trash."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle: "Discard")
        discard.hasDestructiveAction = true
        discard.keyEquivalent = ""
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        recordings.discard(session.id)
    }

    func initializeRecovery() {
        guard !recoveryInitialized else { return }
        recoveryInitialized = true
        recordings.onEvent = { [weak self] event in self?.recordingChanged(event) }
        recordings.initializeRecovery()
    }

    private func recordingChanged(_ event: RecordingService.Event) {
        switch event {
        case .changed:
            publishState()
        case .startedTarget(let target):
            recent.remember(target)
        case .adjustSelection(let area):
            recordingOverlay?.update(area: area)
        case .hideSelection:
            recordingOverlay?.close()
            recordingOverlay = nil
        case .attention:
            showRecovery()
        case .saved(let id, let url):
            if quitWhenSaved { quit() }
            else {
                publishState()
                if recovery.records[id]?.automation == nil { editor.showRecording(url) }
            }
        case .failed(let id, let capture):
            quitWhenSaved = false
            if capture { discardHistoryOnQuit = false }
            publishState()
            if recovery.records[id]?.automation == nil { showRecovery() }
        case .discarded:
            if quitWhenSaved { quitWhenSaved = false; quit() }
        }
    }

    private func publishState() {
        let status: RecorderStatus
        if recovery.isSaving { status = recovery.stalled.isEmpty ? .saving : .saveDelayed }
        else if let session = recordings.active {
            status = switch session.phase {
            case .starting: session.delayed ? .startDelayed : .starting
            case .recording: .recording
            case .pausing: session.delayed ? .pauseDelayed : .pausing
            case .paused: .paused
            case .resuming: session.delayed ? .startDelayed : .resuming
            case .stopping: session.delayed ? .stopDelayed : .stopping
            case .failed: .stopDelayed
            default: .ready
            }
        } else if countdown != nil { status = .countingDown }
        else if committingSelection { status = .starting }
        else if picker != nil || mediaPicker != nil || preparation != nil { status = .selecting }
        else { status = recovery.hasInterruptedRecordings || !recovery.loadIssues.isEmpty ? .recovery : .ready }
        RecorderMenu.shared.update(status)
    }

    func showRecovery() { recoveryWindow.present() }

    private func confirmRecoveryQuit() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Quit and recover later?"
        alert.informativeText = "Completed segments are protected and will appear in Recording Recovery next time. An unfinished segment may be unusable."
        alert.addButton(withTitle: "Keep Waiting")
        alert.addButton(withTitle: "Quit and Recover Later")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func quitForRecovery() {
        guard confirmRecoveryQuit() else { return }
        forceRecoveryQuit = true
        quit()
    }

    func showHistory() { history.present() }
    func importRecordings(_ urls: [URL]) { history.importFiles(urls) }
    func chooseVideo() { history.chooseFiles() }
    func openOriginal(_ url: URL) { editor.showRecording(url) }

    func reopenEditor() -> Bool {
        guard NSApp.activationPolicy() == .regular, let window = editor.window,
              window.isMiniaturized else { return false }
        window.deminiaturize(nil)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        return true
    }

    func quit() { requestExit?() }

    func resumeScreenPermissionRequest() {
        guard UserDefaults.standard.bool(forKey: RecordingPermission.pendingScreenKey) else { return }
        RecordingPermission.screen.clearScreenRequest()
        if RecordingPermission.screen.isGranted { chooseRegion() }
    }

    private func cancelPreparation() {
        preparation?.cancel()
        RecordingPermission.screen.clearScreenRequest()
    }

    func dismissPicker() {
        if let picker { picker.finish(nil) }
        else if let mediaPicker { mediaPicker.close() }
        else if countdown != nil || !committingSelection { cancelPreparation() }
    }
    var recordedTimecode: String {
        let elapsed = (recordings.active?.elapsed ?? .zero).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        return VideoTimecode.format(seconds, frameRate: recordings.active?.frameRate ?? VideoTimecode.defaultFrameRate)
    }

    func openRecordings() {
        do {
            try FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(recordingsDirectory)
        } catch {
            showAlert("Could not open the recordings folder", detail: error.localizedDescription)
        }
    }

    func canQuit() -> Bool {
        if !discardHistoryOnQuit {
            do { try RecordingLibrary.shared.flush() }
            catch {
                let alert = NSAlert()
                alert.messageText = "Editing settings have not been saved"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "Go Back")
                alert.addButton(withTitle: "Quit Anyway")
                guard alert.runModal() == .alertSecondButtonReturn else {
                    forceRecoveryQuit = false
                    return false
                }
                discardHistoryOnQuit = true
            }
        }
        if forceRecoveryQuit { return true }
        if recordings.active?.delayed == true || recordings.active?.phase == .failed || !recovery.stalled.isEmpty {
            return confirmRecoveryQuit()
        }
        if recovery.isSaving {
            quitWhenSaved = true
            return false
        }
        if recordings.active != nil {
            quitWhenSaved = true
            stop()
            return false
        }
        preparation?.cancel()
        picker?.finish(nil)
        mediaPicker?.close()
        return true
    }

    private enum Permission: String { case camera = "Camera", microphone = "Microphone" }

    private func showPermissionHelp(_ permission: Permission) -> Bool {
        let notice: (heading: String, explanation: String) = switch permission {
        case .microphone:
            ("Allow Microphone Access", "Enable Kap2 under Microphone in Privacy & Security to record your voice.")
        case .camera:
            ("Allow Camera Access", "Enable Kap2 under Camera in Privacy & Security, then try recording again.")
        }
        let response = PermissionHelpPanel(heading: notice.heading, explanation: notice.explanation,
                                           canContinueWithoutMicrophone: permission == .microphone).present()
        if response == .openSettings,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(permission.rawValue)") {
            NSWorkspace.shared.open(url)
        }
        return response == .continueWithoutMicrophone
    }

    private func showAlert(_ message: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
