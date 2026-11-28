import AppKit
import AVFoundation
import ScreenCaptureKit
import OSLog

private let captureLog = Logger(subsystem: "com.bubkoo.kap2", category: "recording")

@_cdecl("kap2_set_status_callback")
@MainActor
func kap2SetStatusCallback(_ callback: @escaping @convention(c) (Int32) -> Void) {
    Recorder.shared.statusChanged = callback
}

private let audioPreferencesKey = "recordingAudioSources"

@_cdecl("kap2_audio_preferences")
func kap2AudioPreferences() -> Int32 {
    Int32(clamping: UserDefaults.standard.integer(forKey: audioPreferencesKey))
}

@_cdecl("kap2_set_audio_preferences")
func kap2SetAudioPreferences(_ sources: Int32) {
    UserDefaults.standard.set(Int(sources), forKey: audioPreferencesKey)
}

private struct AudioSources: OptionSet {
    let rawValue: Int32
    static let system = Self(rawValue: 1)
    static let microphone = Self(rawValue: 2)
}

@_cdecl("kap2_choose_region")
@MainActor
func kap2ChooseRegion() {
    Recorder.shared.chooseRegion()
}

@_cdecl("kap2_toggle_recording_pause")
@MainActor
func kap2ToggleRecordingPause() {
    Recorder.shared.afterMenuTracking {
        captureLog.info("action=pause-toggle")
        Recorder.shared.togglePause()
    }
}

@_cdecl("kap2_stop_recording")
@MainActor
func kap2StopRecording() {
    Recorder.shared.afterMenuTracking {
        captureLog.info("action=stop")
        Recorder.shared.stop()
    }
}

@_cdecl("kap2_open_recordings")
@MainActor
func kap2OpenRecordings() {
    Recorder.shared.openRecordings()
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
func kap2InitializeRecovery() { Recorder.shared.initializeRecovery() }

@_cdecl("kap2_show_recovery")
@MainActor
func kap2ShowRecovery() { Recorder.shared.showRecovery() }

@_cdecl("kap2_can_quit")
@MainActor
func kap2CanQuit() -> Bool {
    Recorder.shared.canQuit()
}

@MainActor
private final class Recorder {
    static let shared = Recorder()

    var statusChanged: ((Int32) -> Void)?

    private lazy var editor: Editor = {
        let editor = Editor()
        editor.onShowHistory = { [weak self] in self?.showHistory() }
        editor.onImport = { [weak self] urls in self?.importRecordings(urls) }
        return editor
    }()
    private lazy var history = LibraryWindow { [weak self] url in self?.editor.showRecording(url) }
    private let recovery = RecordingRecovery()
    private lazy var recoveryWindow = RecoveryWindow(recovery: recovery,
        onOpen: { [weak self] url in self?.editor.showRecording(url) },
        onStop: { [weak self] in self?.stop() },
        onQuit: { [weak self] in self?.quitForRecovery() })
    private var recoveryInitialized = false
    private var forceRecoveryQuit = false
    private var discardHistoryOnQuit = false
    private var picker: RegionPicker?
    private var session: Session?
    private var requestingPermission = false
    private var quitWhenSaved = false

    private var recordingsDirectory: URL {
        URL.moviesDirectory.appending(path: "Kap2", directoryHint: .isDirectory)
    }

    func chooseRegion() {
        guard picker == nil, session == nil, !recovery.isSaving, !requestingPermission, !quitWhenSaved else { return }
        requestingPermission = true
        let audio = AudioSources(rawValue: kap2AudioPreferences())
        Task {
            defer { requestingPermission = false }
            await preparePicker(audio: audio)
        }
    }

    private func preparePicker(audio: AudioSources) async {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            showPermissionHelp()
            return
        }

        if audio.contains(.microphone) {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            let allowed = status == .authorized
            let granted = status == .notDetermined ? await AVCaptureDevice.requestAccess(for: .audio) : allowed
            guard granted else {
                showPermissionHelp(microphone: true)
                return
            }
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            showAlert("Could not list recording sources", detail: error.localizedDescription)
            return
        }
        guard !recovery.isSaving else { return }
        let candidates = content.windows.filter { window in
            window.windowLayer == 0 && window.frame.width >= 80 && window.frame.height >= 60 &&
            window.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
        }
        let picker = RegionPicker(candidates: candidates) { [weak self] region in
            guard let self else { return }
            self.picker = nil
            if let region { self.start(region, audio: audio) } else { self.publishState() }
        }
        self.picker = picker
        statusChanged?(1)
        NSApp.activate(ignoringOtherApps: true)
        picker.show()
    }

    private func start(_ region: CaptureRegion, audio: AudioSources) {
        let id = UUID()
        let date = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "-")
        let name = "Kap2-\(date)-\(id.uuidString.prefix(8)).mp4"
        let directory = recordingsDirectory
        do { try recovery.create(id: id, destination: directory.appending(path: name), capturing: true) }
        catch { showAlert("Could not protect recording", detail: error.localizedDescription); publishState(); return }
        let session = Session(id: id, region: region, audio: audio)
        self.session = session
        startSegment(session)
    }

    func afterMenuTracking(_ action: @escaping @MainActor @Sendable () -> Void) {
        // Tauri can dispatch inline on the main thread during an AppKit menu action.
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated { action() }
        }
    }

    private func startSegment(_ session: Session) {
        let segment = CaptureSegment()
        session.segment = segment
        publishState()
        watchTransition(session, segment: segment)
        Task {
            do {
                try await startCapture(session, segment: segment)
            } catch {
                guard self.session === session, session.segment === segment else { return }
                fail(session, error)
            }
        }
    }

    private func startCapture(_ session: Session, segment: CaptureSegment) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard self.session === session, session.segment === segment else { return }
        guard session.phase == .starting || session.phase == .resuming else { return }
        let filter: SCContentFilter
        let config = SCStreamConfiguration()
        let rect: CGRect?
        switch session.region {
        case let .display(id, selection):
            guard let display = content.displays.first(where: { $0.displayID == id }) else {
                throw CaptureError.displayUnavailable
            }
            let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            rect = selection
        case let .window(id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else {
                throw CaptureError.windowUnavailable
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            config.ignoreShadowsSingleWindow = true
            rect = nil
        }
        if let rect { config.sourceRect = rect }
        let size = rect?.size ?? filter.contentRect.size
        let scale = CGFloat(filter.pointPixelScale)
        let pixelSize = session.pixelSize ?? (
            max(2, Int((size.width * scale).rounded(.down)) / 2 * 2),
            max(2, Int((size.height * scale).rounded(.down)) / 2 * 2)
        )
        session.pixelSize = pixelSize
        (config.width, config.height) = pixelSize
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = true
        config.capturesAudio = session.audio.contains(.system)
        config.captureMicrophone = session.audio.contains(.microphone)
        config.excludesCurrentProcessAudio = true

        let configuration = SCRecordingOutputConfiguration()
        let url = try recovery.beginPart(session.id)
        configuration.outputURL = url
        configuration.outputFileType = .mp4
        configuration.videoCodecType = .h264
        let delegate = CaptureDelegate(sessionID: session.id, segmentID: segment.id)
        let stream = SCStream(filter: filter, configuration: config, delegate: delegate)
        let output = SCRecordingOutput(configuration: configuration, delegate: delegate)
        try stream.addRecordingOutput(output)

        segment.stream = stream
        segment.delegate = delegate
        segment.output = output
        segment.url = url
        segment.completion.outputPending = true
        do {
            try await stream.startCapture()
        } catch {
            guard self.session === session, session.segment === segment else { return }
            segment.startReturned = true
            // A failed start without a writer start leaves an unconfirmed file, if any.
            if !segment.outputStarted {
                segment.completion.streamStopped = true
                segment.completion.outputPending = false
            }
            throw error
        }
        guard self.session === session, session.segment === segment else { return }
        segment.startReturned = true
        if session.isClosing { requestStop(session, segment: segment) }
    }

    func togglePause() {
        guard let session else { return }
        switch session.phase {
        case .recording:
            guard let segment = session.segment, transition(session, to: .pausing) else { return }
            // Finalize one stream/output pair per segment. Removing just the output
            // from a live stream can leave the system writer running indefinitely.
            watchTransition(session, segment: segment)
            requestStop(session, segment: segment)
        case .paused:
            if transition(session, to: .resuming) { startSegment(session) }
        default:
            break
        }
    }

    func stop() {
        guard let session else {
            if recovery.isSaving { showRecovery() }
            else { picker?.finish(nil) }
            return
        }
        if session.phase == .stopping || session.phase == .failed {
            showRecovery()
            return
        }
        beginStopping(session)
    }

    private func beginStopping(_ session: Session) {
        guard transition(session, to: .stopping) else { return }
        guard let segment = session.segment else { saveRecording(session); return }
        watchTransition(session, segment: segment)
        requestStop(session, segment: segment)
    }

    private func requestStop(_ session: Session, segment: CaptureSegment) {
        guard session.isClosing else { return }
        if segment.stream == nil { segment.completion.streamStopped = true }
        if segment.completion.streamStopped {
            finishSegment(session, segment: segment)
            return
        }
        guard let stream = segment.stream, !segment.stopIssued, segment.startReturned || segment.outputStarted else { return }
        segment.stopIssued = true
        captureLog.info("capture-stop-request phase=\(session.phase.rawValue, privacy: .public)")
        Task {
            do {
                try await stream.stopCapture()
                guard self.session === session, session.segment === segment else { return }
                segment.completion.streamStopped = true
                finishSegment(session, segment: segment)
            } catch {
                guard self.session === session, session.segment === segment,
                      !segment.completion.streamStopped else { return }
                let failure = error as NSError
                if failure.domain == SCStreamErrorDomain,
                   failure.code == SCStreamError.Code.attemptToStopStreamState.rawValue {
                    // A system stop may already be underway. Wait for its terminal delegate.
                    return
                }
                segment.stopIssued = false
                fail(session, error)
            }
        }
    }

    private func watchTransition(_ session: Session, segment: CaptureSegment) {
        session.watchdog?.cancel()
        session.watchdog = Task { [weak self, weak session, weak segment] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, let session, let segment,
                  self.session === session, session.segment === segment,
                  session.phase != .recording, session.phase != .paused else { return }
            session.delayed = true
            let action = switch session.phase {
            case .starting, .resuming: "Starting"
            case .pausing: "Pausing"
            default: "Stopping"
            }
            let previous = self.recovery.records[session.id]?.issue.map { $0 + "\n" } ?? ""
            let message = previous + "\(action) is taking longer than expected. Completed segments are protected."
            do { try self.recovery.setPhase(session.id, session.phase, issue: message) }
            catch { self.recovery.report(session.id, message + " " + error.localizedDescription) }
            self.publishState()
            self.showRecovery()
        }
    }

    private func current(_ sessionID: UUID, _ segmentID: UUID) -> (Session, CaptureSegment)? {
        guard let session, session.id == sessionID, let segment = session.segment,
              segment.id == segmentID else { return nil }
        return (session, segment)
    }

    func outputStarted(_ sessionID: UUID, _ segmentID: UUID) {
        guard let (session, segment) = current(sessionID, segmentID),
              segment.completion.outputPending else { return }
        segment.outputStarted = true
        if session.isClosing {
            requestStop(session, segment: segment)
        } else if session.phase == .starting || session.phase == .resuming {
            session.watchdog?.cancel()
            _ = transition(session, to: .recording)
        }
    }

    func outputFinished(_ sessionID: UUID, _ segmentID: UUID) {
        guard let (session, segment) = current(sessionID, segmentID),
              segment.completion.outputPending, let url = segment.url else { return }
        captureLog.info("output-finished phase=\(session.phase.rawValue, privacy: .public)")
        segment.completion.outputPending = false
        do { try recovery.finishPart(session.id, url: url) }
        catch { fail(session, error); return }
        if session.isClosing { finishSegment(session, segment: segment) }
        else { beginStopping(session) }
    }

    func streamStopped(_ sessionID: UUID, _ segmentID: UUID, _ error: any Error) {
        guard let (session, segment) = current(sessionID, segmentID) else { return }
        segment.completion.streamStopped = true
        let failure = error as NSError
        captureLog.info("stream-ended phase=\(session.phase.rawValue, privacy: .public) code=\(failure.code)")
        if failure.domain == SCStreamErrorDomain,
           [SCStreamError.Code.userStopped.rawValue, SCStreamError.Code.systemStoppedStream.rawValue].contains(failure.code) {
            if session.isClosing { finishSegment(session, segment: segment) }
            else { beginStopping(session) }
        } else { fail(session, error) }
    }

    func captureFailed(_ sessionID: UUID, _ segmentID: UUID, _ error: any Error) {
        guard let (session, segment) = current(sessionID, segmentID), segment.completion.outputPending else { return }
        segment.completion.outputPending = false
        fail(session, error)
    }

    private func finishSegment(_ session: Session, segment: CaptureSegment) {
        guard self.session === session, session.segment === segment, session.isClosing,
              segment.completion.claim() else { return }
        session.watchdog?.cancel()
        session.segment = nil
        session.delayed = false
        switch session.phase {
        case .pausing:
            _ = transition(session, to: .paused)
        case .stopping:
            saveRecording(session)
        case .failed:
            release(session)
        default:
            break
        }
    }

    private func saveRecording(_ session: Session) {
        release(session)
        do { try recovery.save(session.id) }
        catch {
            quitWhenSaved = false
            recovery.report(session.id, "Save failed. Original segments are kept. " + error.localizedDescription)
            showRecovery()
        }
    }

    private func fail(_ session: Session, _ error: any Error) {
        guard self.session === session else { return }
        if session.phase != .failed {
            session.phase = .failed
            quitWhenSaved = false
            discardHistoryOnQuit = false
            recovery.report(session.id, "Recording needs attention. All segment files are kept. " + error.localizedDescription)
            showRecovery()
            if let segment = session.segment {
                watchTransition(session, segment: segment)
                requestStop(session, segment: segment)
            } else {
                release(session)
            }
        } else if let segment = session.segment {
            finishSegment(session, segment: segment)
        }
        publishState()
    }

    private func release(_ session: Session) {
        session.watchdog?.cancel()
        self.session = nil
        recovery.endCapture(session.id)
        publishState()
    }

    private func transition(_ session: Session, to phase: RecoveryRecording.Phase) -> Bool {
        session.phase = phase
        session.delayed = false
        do {
            try recovery.setPhase(session.id, phase)
            publishState()
            return true
        } catch {
            fail(session, error)
            return false
        }
    }

    func initializeRecovery() {
        guard !recoveryInitialized else { return }
        recoveryInitialized = true
        recovery.onActivity = { [weak self] in self?.publishState() }
        recovery.onAttention = { [weak self] in self?.showRecovery() }
        recovery.onSettled = { [weak self] id, result in
            guard let self else { return }
            switch result {
            case .success(let url):
                addToHistory(url, recording: id)
                if quitWhenSaved { statusChanged?(5) }
                else { publishState(); editor.showRecording(url) }
            case .failure:
                quitWhenSaved = false
                publishState()
                showRecovery()
            }
        }
        for record in recovery.pendingHistory {
            if let output = record.output, (try? RecoveryFileStamp(output.url)) == output.stamp {
                addToHistory(output.url, recording: record.id)
            }
        }
        publishState()
        if recovery.hasInterruptedRecordings || !recovery.loadIssues.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.showRecovery() }
        }
    }

    private func addToHistory(_ url: URL, recording id: UUID) {
        let library = RecordingLibrary.shared
        do {
            try library.register(url)
            try library.flush()
            try recovery.acknowledgeHistory(id)
        } catch {
            library.report(error)
        }
    }

    private func publishState() {
        let status: Int32
        if recovery.isSaving { status = recovery.stalled.isEmpty ? 4 : 12 }
        else if let session {
            status = switch session.phase {
            case .starting: session.delayed ? 14 : 2
            case .recording: 3
            case .pausing: session.delayed ? 13 : 7
            case .paused: 6
            case .resuming: session.delayed ? 14 : 8
            case .stopping: session.delayed ? 11 : 10
            case .failed: 11
            default: 0
            }
        } else if picker != nil { status = 1 }
        else { status = recovery.hasInterruptedRecordings || !recovery.loadIssues.isEmpty ? 9 : 0 }
        statusChanged?(status)
    }

    func showRecovery() { recoveryWindow.present() }

    private func confirmRecoveryQuit() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Quit and recover later?"
        alert.informativeText = "Completed segments are protected and will appear in Recording Recovery next time. An unfinished segment may be unusable. If macOS is still recording, stop it using the purple recording control in the menu bar."
        alert.addButton(withTitle: "Keep Waiting")
        alert.addButton(withTitle: "Quit and Recover Later")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func quitForRecovery() {
        guard confirmRecoveryQuit() else { return }
        forceRecoveryQuit = true
        statusChanged?(5)
    }

    func showHistory() { history.present() }
    func importRecordings(_ urls: [URL]) { history.importFiles(urls) }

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
        if session?.delayed == true || session?.phase == .failed || !recovery.stalled.isEmpty {
            return confirmRecoveryQuit()
        }
        if recovery.isSaving {
            quitWhenSaved = true
            return false
        }
        if session != nil {
            quitWhenSaved = true
            stop()
            return false
        }
        picker?.finish(nil)
        return true
    }

    private func showPermissionHelp(microphone: Bool = false) {
        let alert = NSAlert()
        alert.messageText = microphone ? "Allow Kap2 to use the microphone" : "Allow Kap2 to record your screen"
        alert.informativeText = microphone
            ? "Allow Kap2 in System Settings > Privacy & Security > Microphone, or turn off Microphone and try again."
            : "Allow Kap2 in System Settings > Privacy & Security > Screen & System Audio Recording, then restart Kap2."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(microphone ? "Microphone" : "ScreenCapture")") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showAlert(_ message: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

@MainActor
private final class Session {
    let id: UUID
    let region: CaptureRegion
    let audio: AudioSources
    var pixelSize: (Int, Int)?
    var segment: CaptureSegment?
    var watchdog: Task<Void, Never>?
    var delayed = false
    var phase = RecoveryRecording.Phase.starting {
        didSet {
            captureLog.info("session=\(self.id.uuidString, privacy: .public) phase=\(self.phase.rawValue, privacy: .public)")
        }
    }

    var isClosing: Bool { phase == .pausing || phase == .stopping || phase == .failed }

    init(id: UUID, region: CaptureRegion, audio: AudioSources) {
        self.id = id
        self.region = region
        self.audio = audio
    }
}

@MainActor
private final class CaptureSegment {
    let id = UUID()
    var stream: SCStream?
    // Keep both objects alive until the stream and writer finish independently.
    var output: SCRecordingOutput?
    var delegate: CaptureDelegate?
    var url: URL?
    var completion = CaptureCompletion()
    var startReturned = false
    var outputStarted = false
    var stopIssued = false
}

private final class CaptureDelegate: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    private let sessionID: UUID
    private let segmentID: UUID

    init(sessionID: UUID, segmentID: UUID) {
        self.sessionID = sessionID
        self.segmentID = segmentID
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor [sessionID, segmentID] in Recorder.shared.outputStarted(sessionID, segmentID) }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor [sessionID, segmentID] in Recorder.shared.outputFinished(sessionID, segmentID) }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor [sessionID, segmentID] in Recorder.shared.captureFailed(sessionID, segmentID, error) }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor [sessionID, segmentID] in Recorder.shared.streamStopped(sessionID, segmentID, error) }
    }
}

private enum CaptureError: LocalizedError {
    case displayUnavailable
    case windowUnavailable

    var errorDescription: String? {
        switch self {
        case .windowUnavailable: "The selected window is closed, minimized or unavailable."
        case .displayUnavailable: "The selected display is disconnected or unavailable."
        }
    }
}
