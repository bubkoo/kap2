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
    captureLog.info("action=pause-toggle")
    Recorder.shared.togglePause()
}

@_cdecl("kap2_stop_recording")
@MainActor
func kap2StopRecording() {
    captureLog.info("action=stop")
    Recorder.shared.stop()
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
    private var discardHistoryOnQuit = false
    private var picker: RegionPicker?
    private var session: Session?
    private var requestingPermission = false
    private var quitWhenSaved = false

    private var recordingsDirectory: URL {
        URL.moviesDirectory.appending(path: "Kap2", directoryHint: .isDirectory)
    }

    func chooseRegion() {
        guard picker == nil, session == nil, !requestingPermission, !quitWhenSaved else { return }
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
        let candidates = content.windows.filter { window in
            window.windowLayer == 0 && window.frame.width >= 80 && window.frame.height >= 60 &&
            window.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
        }
        let picker = RegionPicker(candidates: candidates) { [weak self] region in
            guard let self else { return }
            self.picker = nil
            if let region { self.start(region, audio: audio) } else { self.statusChanged?(0) }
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
        let session = Session(id: id, temporaryURL: directory.appending(path: ".\(name)"),
                              finalURL: directory.appending(path: name))
        self.session = session
        statusChanged?(2)
        Task {
            do {
                try await startCapture(region, audio: audio, session: session)
            } catch {
                await fail(session, error)
            }
        }
    }

    private func startCapture(_ region: CaptureRegion, audio: AudioSources, session: Session) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let filter: SCContentFilter
        let config = SCStreamConfiguration()
        let rect: CGRect?
        switch region {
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
        config.width = max(2, Int((size.width * scale).rounded(.down)) / 2 * 2)
        config.height = max(2, Int((size.height * scale).rounded(.down)) / 2 * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = true
        config.capturesAudio = audio.contains(.system)
        config.captureMicrophone = audio.contains(.microphone)
        config.excludesCurrentProcessAudio = true

        try FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true)
        let delegate = CaptureDelegate(id: session.id)
        let stream = SCStream(filter: filter, configuration: config, delegate: delegate)
        session.stream = stream
        session.delegate = delegate
        try addRecordingOutput(to: stream, session: session, delegate: delegate)

        try await stream.startCapture()
        guard self.session === session else { return }
        session.captureStarted = true
        stopWhenReady(session)
    }

    private func addRecordingOutput(to stream: SCStream, session: Session, delegate: CaptureDelegate) throws {
        let configuration = SCRecordingOutputConfiguration()
        let url = session.temporaryURL.deletingPathExtension()
            .appendingPathExtension("part-\(session.segments.count + 1).mp4")
        configuration.outputURL = url
        configuration.outputFileType = .mp4
        configuration.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: configuration, delegate: delegate)
        session.output = output
        session.outputURL = url
        session.outputStarted = false
        do {
            try stream.addRecordingOutput(output)
        } catch {
            if session.output === output {
                session.output = nil
                session.outputURL = nil
            }
            throw error
        }
    }

    func togglePause() {
        guard let session, let stream = session.stream else { return }
        switch session.phase {
        case .recording:
            guard let output = session.output else { return }
            session.phase = .pausing
            statusChanged?(7)
            do {
                try stream.removeRecordingOutput(output)
            } catch {
                guard self.session === session, session.phase == .pausing else { return }
                session.phase = .recording
                statusChanged?(3)
                showAlert("Could not pause recording", detail: error.localizedDescription)
            }
        case .paused:
            guard let delegate = session.delegate else { return }
            session.phase = .resuming
            statusChanged?(8)
            do {
                try addRecordingOutput(to: stream, session: session, delegate: delegate)
            } catch {
                guard self.session === session, session.phase == .resuming else { return }
                session.phase = .paused
                statusChanged?(6)
                showAlert("Could not resume recording", detail: error.localizedDescription)
            }
        default:
            break
        }
    }

    func stop() {
        guard let session else {
            picker?.finish(nil)
            return
        }
        switch session.phase {
        case .starting:
            session.stopRequested = true
            stopWhenReady(session)
        case .recording, .pausing, .paused, .resuming:
            if let stream = session.stream { stopCapture(session, stream: stream) }
        default:
            break
        }
    }

    private func stopWhenReady(_ session: Session) {
        guard session.phase == .starting else { return }
        // ScreenCaptureKit can start writing before the stream start completion returns.
        guard session.outputStarted || (session.stopRequested && session.captureStarted) else { return }
        if session.stopRequested, let stream = session.stream {
            stopCapture(session, stream: stream)
        } else {
            session.phase = .recording
            statusChanged?(3)
        }
    }

    private func stopCapture(_ session: Session, stream: SCStream) {
        captureLog.info("capture-stop-request phase=\(String(describing: session.phase), privacy: .public)")
        session.phase = .stopping
        statusChanged?(4)
        Task {
            guard self.session === session, session.phase == .stopping, !session.captureStopped else { return }
            do {
                try await stream.stopCapture()
                guard self.session === session, session.phase == .stopping else { return }
                session.captureStopped = true
                await saveWhenReady(session)
            } catch {
                guard self.session === session, !session.captureStopped else { return }
                let failure = error as NSError
                if session.output == nil, failure.domain == SCStreamErrorDomain,
                   failure.code == SCStreamError.Code.attemptToStopStreamState.rawValue {
                    // A system stop can win the race. Its terminal delegate completes the save.
                    return
                }
                await fail(session, error)
            }
        }
    }

    func outputStarted(_ id: UUID, output: ObjectIdentifier) {
        guard let session, session.id == id, session.output.map(ObjectIdentifier.init) == output else { return }
        session.outputStarted = true
        if session.phase == .resuming {
            session.phase = .recording
            statusChanged?(3)
        } else {
            stopWhenReady(session)
        }
    }

    func outputFinished(_ id: UUID, output: ObjectIdentifier) async {
        guard let session, session.id == id, session.phase != .failed,
              session.output.map(ObjectIdentifier.init) == output, let url = session.outputURL else { return }
        captureLog.info("output-finished phase=\(String(describing: session.phase), privacy: .public)")
        session.segments.append(url)
        session.output = nil
        session.outputURL = nil
        switch session.phase {
        case .pausing:
            session.phase = .paused
            statusChanged?(6)
        case .stopping:
            await saveWhenReady(session)
        default:
            // macOS can finish the recording output from its system status item.
            if let stream = session.stream { stopCapture(session, stream: stream) }
        }
    }

    private func saveWhenReady(_ session: Session) async {
        guard self.session === session, session.phase == .stopping,
              session.captureStopped, session.output == nil else { return }
        session.phase = .saving
        do {
            guard let first = session.segments.first else { throw CaptureError.emptyOutput }
            let size = try first.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0 else { throw CaptureError.emptyOutput }
            if session.segments.count == 1 {
                try FileManager.default.moveItem(at: first, to: session.finalURL)
            } else {
                try await RecordingJoin.write(session.segments, to: session.temporaryURL)
                try FileManager.default.moveItem(at: session.temporaryURL, to: session.finalURL)
                for segment in session.segments { try? FileManager.default.removeItem(at: segment) }
            }
            self.session = nil
            if quitWhenSaved {
                statusChanged?(5)
            } else {
                statusChanged?(0)
                editor.showRecording(session.finalURL)
            }
        } catch {
            await fail(session, error)
        }
    }

    func streamStopped(_ id: UUID, _ error: any Error) async {
        guard let session, session.id == id, session.phase != .failed, session.phase != .saving else { return }
        session.captureStopped = true
        let failure = error as NSError
        captureLog.info("stream-ended phase=\(String(describing: session.phase), privacy: .public) code=\(failure.code)")
        if failure.domain == SCStreamErrorDomain,
           [SCStreamError.Code.userStopped.rawValue, SCStreamError.Code.systemStoppedStream.rawValue].contains(failure.code) {
            session.phase = .stopping
            statusChanged?(4)
            await saveWhenReady(session)
        } else {
            await fail(session, error)
        }
    }

    func captureFailed(_ id: UUID, output: ObjectIdentifier, _ error: any Error) async {
        guard let session, session.id == id, session.output.map(ObjectIdentifier.init) == output else { return }
        await fail(session, error)
    }

    private func fail(_ session: Session, _ error: any Error) async {
        guard self.session === session, session.phase != .failed else { return }
        session.phase = .failed
        if let stream = session.stream, !session.captureStopped {
            do {
                try await stream.stopCapture()
                session.captureStopped = true
            } catch {
                // A failed stop is not evidence that the system writer released the file.
            }
        }
        if session.stream == nil || session.captureStopped, let outputURL = session.outputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
        quitWhenSaved = false
        discardHistoryOnQuit = false
        self.session = nil
        statusChanged?(0)
        if !CGPreflightScreenCaptureAccess() {
            showPermissionHelp()
        } else {
            showAlert("Recording failed", detail: error.localizedDescription)
        }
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
                guard alert.runModal() == .alertSecondButtonReturn else { return false }
                discardHistoryOnQuit = true
            }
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
    enum Phase { case starting, recording, pausing, paused, resuming, stopping, saving, failed }

    let id: UUID
    let temporaryURL: URL
    let finalURL: URL
    var stream: SCStream?
    var output: SCRecordingOutput?
    var delegate: CaptureDelegate?
    var phase = Phase.starting {
        didSet {
            captureLog.info("session=\(self.id.uuidString, privacy: .public) phase=\(String(describing: self.phase), privacy: .public)")
        }
    }
    var captureStarted = false
    var outputStarted = false
    var stopRequested = false
    var captureStopped = false
    var outputURL: URL?
    var segments: [URL] = []

    init(id: UUID, temporaryURL: URL, finalURL: URL) {
        self.id = id
        self.temporaryURL = temporaryURL
        self.finalURL = finalURL
    }
}

private final class CaptureDelegate: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    private let id: UUID

    init(id: UUID) { self.id = id }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        let output = ObjectIdentifier(recordingOutput)
        Task { @MainActor [id] in Recorder.shared.outputStarted(id, output: output) }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        let output = ObjectIdentifier(recordingOutput)
        Task { @MainActor [id] in await Recorder.shared.outputFinished(id, output: output) }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        let output = ObjectIdentifier(recordingOutput)
        Task { @MainActor [id] in await Recorder.shared.captureFailed(id, output: output, error) }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor [id] in await Recorder.shared.streamStopped(id, error) }
    }
}

private enum CaptureError: LocalizedError {
    case displayUnavailable
    case windowUnavailable
    case emptyOutput

    var errorDescription: String? {
        switch self {
        case .windowUnavailable: "The selected window is closed, minimized or unavailable."
        case .displayUnavailable: "The selected display is disconnected or unavailable."
        case .emptyOutput: "No video was saved. Please try recording again."
        }
    }
}
