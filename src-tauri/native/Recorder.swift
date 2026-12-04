import AppKit
import AVFoundation
import ScreenCaptureKit
import OSLog

@_cdecl("kap2_set_quit_callback")
@MainActor
func kap2SetQuitCallback(_ callback: @escaping @convention(c) () -> Void) {
    Recorder.shared.requestExit = callback
}

@MainActor private var audioPreferencesChanged: (@convention(c) (Int32) -> Void)?

@_cdecl("kap2_audio_preferences")
func kap2AudioPreferences() -> Int32 {
    SettingsStore.shared.current.audioSources
}

@_cdecl("kap2_set_audio_source")
@MainActor
func kap2SetAudioSource(_ source: Int32, _ enabled: Bool) {
    changeAudioPreferences { enabled ? $0 | source : $0 & ~source }
}

@MainActor
func changeAudioPreferences(_ change: (Int32) -> Int32) {
    do { try SettingsStore.shared.update { $0.audioSources = change($0.audioSources) } }
    catch { AppOptions.shared.publish(issue: L10n.describe(error)) }
    publishAudioPreferences()
}

@MainActor
func publishAudioPreferences() {
    audioPreferencesChanged?(kap2AudioPreferences())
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

@_cdecl("kap2_reopen")
@MainActor
func kap2Reopen(_ hasVisibleWindows: Bool) {
    // A background launch can also send a reopen event.
    guard NSApp.isActive else { return }
    let recorder = Recorder.shared
    if !recorder.reopenMinimizedWindow(), !hasVisibleWindows {
        recorder.chooseRegion()
    }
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

    private var editors: [UUID: Editor] = [:]
    private lazy var history = LibraryWindow { [weak self] url in self?.openOriginal(url) }
    let recordings = RecordingService()
    private var recovery: RecordingRecovery { recordings.recovery }
    private var recordingOverlay: RecordingSelectionOverlay?
    var canStartAutomation: Bool {
        recordings.active == nil && !recovery.isSaving && picker == nil && mediaPicker == nil &&
            preparation == nil && !quitWhenSaved
    }
    private lazy var recoveryWindow = RecoveryWindow(recovery: recovery,
        onOpen: { [weak self] url in self?.openOriginal(url) },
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
        guard !Task.isCancelled, !recovery.isSaving else { return }
        // Area and display selection only need the current screen geometry.
        let displays = NSScreen.screens.compactMap(\.captureDisplayID)
        let initial: CaptureRegion?
        if case .display(let display) = recent.target {
            initial = display.displayID(in: displays).map { .display($0, display.area) }
        } else { initial = nil }
        let picker = RegionPicker(initial: initial, recentAreas: recent.availableAreas(in: displays)) { [weak self] region, overlay in
            guard let self else { overlay?.close(); return }
            self.picker = nil
            guard let region else { self.publishState(); return }
            guard let target = CaptureTarget(selection: region) else {
                overlay?.close()
                self.publishState()
                self.showAlert(L10n.text("recording.targetUnavailable"), detail: L10n.text("recording.chooseAvailableTarget"))
                return
            }
            self.confirmCapture(target, region: region, overlay: overlay)
        }
        self.picker = picker
        NSApp.activate(ignoringOtherApps: true)
        if case .window(let target) = recent.target {
            picker.show(restoringWindow: {
                let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                return content?.windows.first { target.matches($0, requireSameTitle: true) }
            })
        } else {
            picker.show()
        }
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
            let preferredAudio = AudioSources(rawValue: kap2AudioPreferences())
            guard let audio = await Self.audioForScreenCapture(preferredAudio,
                authorizeMicrophone: { await Self.authorize(.audio) },
                continueWithoutMicrophone: { self.showPermissionHelp(.microphone) }) else { return }
            guard await waitForCountdown(region: region, overlay: pendingOverlay) else { return }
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

    private func waitForCountdown(region: CaptureRegion? = nil, overlay: RecordingSelectionOverlay? = nil) async -> Bool {
        guard !Task.isCancelled, !recovery.isSaving else { return false }
        guard AppOptions.shared.recordingCountdown else {
            overlay?.lightenMask(over: 0)
            return true
        }
        let panel = RecordingCountdown(region: region) { [weak self] in self?.cancelPreparation() }
        countdown = panel
        defer { countdown = nil }
        publishState()
        let completed = await panel.wait { duration in overlay?.lightenMask(over: duration) }
        return completed && !Task.isCancelled && !recovery.isSaving
    }

    private static func authorize(_ type: AVMediaType) async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: type)
        return status == .notDetermined ? await AVCaptureDevice.requestAccess(for: type) : status == .authorized
    }

    static func audioForScreenCapture(_ preferred: AudioSources, authorizeMicrophone: () async -> Bool,
                                      continueWithoutMicrophone: () -> Bool) async -> AudioSources? {
        guard preferred.contains(.microphone) else { return preferred }
        let granted = await authorizeMicrophone()
        guard !Task.isCancelled else { return nil }
        if granted { return preferred }
        guard continueWithoutMicrophone() else { return nil }
        // The permission dialog changes the current capture's inputs.
        return preferred.subtracting(.microphone)
    }

    private func start(_ source: RecordingSource, overlay: RecordingSelectionOverlay? = nil) {
        do {
            try recordings.start(source)
            recordingOverlay = overlay
        } catch {
            overlay?.close()
            showAlert(L10n.text("recording.protectionError"), detail: L10n.describe(error))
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
        alert.messageText = L10n.text("recording.discardConfirm")
        alert.informativeText = L10n.text("recording.discardDetail")
        alert.addButton(withTitle: L10n.text("common.cancel")).keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle: L10n.text("recording.discard"))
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
            switch recordings.active?.phase {
            case .recording, .pausing, .paused, .resuming:
                recordingOverlay?.setStopAction { [weak self] in self?.stop() }
            default:
                recordingOverlay?.setStopAction(nil)
            }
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
                if recovery.records[id]?.automation == nil { openOriginal(url) }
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
        else { status = recovery.hasRecoverableRecordings ? .recovery : .ready }
        RecorderMenu.shared.update(status)
    }

    func showRecovery() { recoveryWindow.present() }

    private func confirmRecoveryQuit() -> Bool {
        let alert = NSAlert()
        alert.messageText = L10n.text("recovery.quitConfirm")
        alert.informativeText = L10n.text("recovery.quitDetail")
        alert.addButton(withTitle: L10n.text("recovery.wait"))
        alert.addButton(withTitle: L10n.text("recovery.quit"))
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
    func openOriginal(_ url: URL, onReady: ((Editor) -> Void)? = nil) {
        dismissPicker()
        do {
            let entry = try RecordingLibrary.shared.register(url)
            if let editor = editors[entry.id] {
                if editor.uses(entry) {
                    editor.present()
                    if let onReady { editor.whenReady(onReady) }
                    return
                }
                editor.closeForChangedSource(entry)
            }
            let id = entry.id
            let editor = Editor()
            editor.onImport = { [weak self] urls in self?.importRecordings(urls) }
            editor.onClose = { [weak self] in self?.editors.removeValue(forKey: id) }
            editors[id] = editor
            editor.showRecording(entry)
            if let onReady { editor.whenReady(onReady) }
        } catch {
            showAlert(L10n.text("editor.openError"), detail: L10n.describe(error))
        }
    }

    func reopenMinimizedWindow() -> Bool {
        guard NSApp.activationPolicy() == .regular,
              !NSApp.orderedWindows.contains(where: { $0.canBecomeMain && $0.isVisible }),
              let window = NSApp.windows.first(where: \.isMiniaturized) else { return false }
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
            showAlert(L10n.text("history.recording.folderError"), detail: L10n.describe(error))
        }
    }

    func canQuit() -> Bool {
        if !discardHistoryOnQuit {
            do { try RecordingLibrary.shared.flush() }
            catch {
                let alert = NSAlert()
                alert.messageText = L10n.text("recording.unsavedEdits")
                alert.informativeText = L10n.describe(error)
                alert.addButton(withTitle: L10n.text("common.back"))
                alert.addButton(withTitle: L10n.text("menu.quitAnyway"))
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
            (L10n.text("permissions.microphoneTitle"), L10n.text("permissions.microphoneHint"))
        case .camera:
            (L10n.text("permissions.cameraTitle"), L10n.text("permissions.cameraHint"))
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
