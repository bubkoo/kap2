import AppKit
import AVFoundation
import ScreenCaptureKit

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

@_cdecl("kap2_stop_recording")
@MainActor
func kap2StopRecording() {
    Recorder.shared.stop()
}

@_cdecl("kap2_open_recordings")
@MainActor
func kap2OpenRecordings() {
    Recorder.shared.openRecordings()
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

    private lazy var editor = Editor()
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
            showAlert("无法列出录制目标", detail: error.localizedDescription)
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
        let outputConfig = SCRecordingOutputConfiguration()
        outputConfig.outputURL = session.temporaryURL
        outputConfig.outputFileType = .mp4
        outputConfig.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: outputConfig, delegate: delegate)
        try stream.addRecordingOutput(output)
        session.stream = stream
        session.output = output
        session.delegate = delegate

        try await stream.startCapture()
        guard self.session === session else { return }
        session.captureStarted = true
        stopWhenReady(session)
    }

    func stop() {
        guard let session else {
            picker?.finish(nil)
            return
        }
        guard session.phase == .starting || session.phase == .recording else { return }
        session.stopRequested = true
        stopWhenReady(session)
    }

    private func stopWhenReady(_ session: Session) {
        guard session.phase == .starting || session.phase == .recording else { return }
        // ScreenCaptureKit can start writing before the stream start completion returns.
        guard session.outputStarted || (session.stopRequested && session.captureStarted) else { return }
        session.phase = .recording
        guard session.stopRequested, let stream = session.stream else {
            statusChanged?(3)
            return
        }
        stopCapture(session, stream: stream)
    }

    private func stopCapture(_ session: Session, stream: SCStream) {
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
                if session.outputFinished, failure.domain == SCStreamErrorDomain,
                   failure.code == SCStreamError.Code.attemptToStopStreamState.rawValue {
                    // A system stop can win the race. Its terminal delegate completes the save.
                    return
                }
                await fail(session, error)
            }
        }
    }

    func outputStarted(_ id: UUID) {
        guard let session, session.id == id, session.phase == .starting else { return }
        session.outputStarted = true
        stopWhenReady(session)
    }

    func outputFinished(_ id: UUID) async {
        guard let session, session.id == id, session.phase != .failed else { return }
        session.outputFinished = true
        if session.phase == .stopping {
            await saveWhenReady(session)
        } else if let stream = session.stream {
            // macOS can finish the recording output from its system status item.
            stopCapture(session, stream: stream)
        }
    }

    private func saveWhenReady(_ session: Session) async {
        guard session.captureStopped, session.outputFinished else { return }
        do {
            let size = try session.temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0 else { throw CaptureError.emptyOutput }
            try FileManager.default.moveItem(at: session.temporaryURL, to: session.finalURL)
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
        guard let session, session.id == id, session.phase != .failed else { return }
        session.captureStopped = true
        let failure = error as NSError
        if failure.domain == SCStreamErrorDomain,
           [SCStreamError.Code.userStopped.rawValue, SCStreamError.Code.systemStoppedStream.rawValue].contains(failure.code) {
            session.phase = .stopping
            statusChanged?(4)
            await saveWhenReady(session)
        } else {
            await fail(session, error)
        }
    }

    func captureFailed(_ id: UUID, _ error: any Error) async {
        guard let session, session.id == id else { return }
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
        if !session.outputFinished && (session.stream == nil || session.captureStopped) {
            try? FileManager.default.removeItem(at: session.temporaryURL)
        }
        quitWhenSaved = false
        self.session = nil
        statusChanged?(0)
        if !CGPreflightScreenCaptureAccess() {
            showPermissionHelp()
        } else {
            showAlert("录制失败", detail: error.localizedDescription)
        }
    }

    func openRecordings() {
        do {
            try FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(recordingsDirectory)
        } catch {
            showAlert("无法打开录制文件夹", detail: error.localizedDescription)
        }
    }

    func canQuit() -> Bool {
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
        alert.messageText = microphone ? "允许 Kap2 使用麦克风" : "允许 Kap2 录制屏幕"
        alert.informativeText = microphone
            ? "请在系统设置的「隐私与安全性 → 麦克风」中允许 Kap2，或关闭「麦克风」后重新开始录制。"
            : "请在系统设置的「隐私与安全性」中允许 Kap2 录制屏幕，然后重启 Kap2。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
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
    enum Phase { case starting, recording, stopping, failed }

    let id: UUID
    let temporaryURL: URL
    let finalURL: URL
    var stream: SCStream?
    var output: SCRecordingOutput?
    var delegate: CaptureDelegate?
    var phase = Phase.starting
    var captureStarted = false
    var outputStarted = false
    var stopRequested = false
    var captureStopped = false
    var outputFinished = false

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
        Task { @MainActor [id] in Recorder.shared.outputStarted(id) }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor [id] in await Recorder.shared.outputFinished(id) }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        reportFailure(error)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor [id] in await Recorder.shared.streamStopped(id, error) }
    }

    private func reportFailure(_ error: any Error) {
        Task { @MainActor [id] in await Recorder.shared.captureFailed(id, error) }
    }
}

private enum CaptureError: LocalizedError {
    case displayUnavailable
    case windowUnavailable
    case emptyOutput

    var errorDescription: String? {
        switch self {
        case .windowUnavailable: "所选窗口已关闭、最小化或无法录制。"
        case .displayUnavailable: "所选显示器已断开或无法录制。"
        case .emptyOutput: "录制未生成可保存的视频。请重新录制。"
        }
    }
}
