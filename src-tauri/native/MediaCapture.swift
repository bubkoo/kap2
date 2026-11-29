import AVFoundation

enum MediaCaptureMode: String, Sendable { case camera, device }

struct MediaCaptureTarget: Sendable {
    let mode: MediaCaptureMode
    let videoID: String
    var microphoneID: String?
}

// AVCaptureSession and its output are only configured and stopped on this queue.
final class MediaCapture: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case started(frameRate: Int)
        case finished(usable: Bool, error: (any Error)?)
    }

    private let queue = DispatchQueue(label: "com.bubkoo.kap2.media-capture", qos: .userInitiated)
    private let onEvent: @MainActor @Sendable (Event) -> Void
    private var session: AVCaptureSession?
    private var output: AVCaptureMovieFileOutput?
    private var observers: [NSObjectProtocol] = []
    private var stopRequested = false
    private var stopIssued = false
    private var finished = false
    private var interruption: (any Error)?

    init(onEvent: @escaping @MainActor @Sendable (Event) -> Void) {
        self.onEvent = onEvent
    }

    func start(_ target: MediaCaptureTarget, to url: URL) {
        queue.async {
            do {
                guard let video = AVCaptureDevice(uniqueID: target.videoID), video.isConnected else {
                    throw MediaCaptureError.videoUnavailable(target.mode)
                }
                let microphone: AVCaptureDevice?
                if let id = target.microphoneID {
                    guard let input = AVCaptureDevice(uniqueID: id), input.isConnected else {
                        throw MediaCaptureError.microphoneUnavailable
                    }
                    microphone = input
                } else {
                    microphone = nil
                }
                let session = AVCaptureSession()
                let output = AVCaptureMovieFileOutput()
                try self.configure(session, video: video, microphone: microphone, output: output, mode: target.mode)
                self.session = session
                self.output = output
                self.observeInterruption(session, target: target)
                session.startRunning()
                guard session.isRunning else { throw MediaCaptureError.couldNotStart }
                output.startRecording(to: url, recordingDelegate: self)
            } catch {
                self.finish(usable: false, error: error)
            }
        }
    }

    func stop() {
        queue.async {
            self.stopRequested = true
            self.stopOutput()
        }
    }

    private func configure(_ session: AVCaptureSession, video: AVCaptureDevice, microphone: AVCaptureDevice?,
                           output: AVCaptureMovieFileOutput, mode: MediaCaptureMode) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        let input = try AVCaptureDeviceInput(device: video)
        guard session.canAddInput(input) else { throw MediaCaptureError.videoUnavailable(mode) }
        session.addInput(input)
        if mode == .camera, session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        if let microphone {
            let audio = try AVCaptureDeviceInput(device: microphone)
            guard session.canAddInput(audio) else { throw MediaCaptureError.microphoneUnavailable }
            session.addInput(audio)
        }
        guard session.canAddOutput(output) else { throw MediaCaptureError.couldNotStart }
        session.addOutput(output)
    }

    private func observeInterruption(_ session: AVCaptureSession, target: MediaCaptureTarget) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session,
                                             queue: nil) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            self?.interrupt(error ?? MediaCaptureError.couldNotStart)
        })
        observers.append(center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil,
                                             queue: nil) { [weak self] note in
            guard let id = (note.object as? AVCaptureDevice)?.uniqueID else { return }
            if id == target.videoID { self?.interrupt(MediaCaptureError.videoDisconnected(target.mode)) }
            else if id == target.microphoneID { self?.interrupt(MediaCaptureError.microphoneDisconnected) }
        })
    }

    private func interrupt(_ error: any Error) {
        queue.async {
            guard !self.finished else { return }
            if self.interruption == nil { self.interruption = error }
            self.stopRequested = true
            self.stopOutput()
        }
    }

    private func stopOutput() {
        guard !stopIssued, let output, output.isRecording else { return }
        stopIssued = true
        output.stopRecording()
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        queue.async {
            guard !self.finished else { return }
            let video = self.session?.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }
                .first { $0.hasMediaType(.video) || $0.hasMediaType(.muxed) }
            let frameDuration = video?.activeVideoMinFrameDuration.seconds ?? .nan
            self.emit(.started(frameRate: VideoTimecode.nominalRate(1 / frameDuration)))
            if self.stopRequested { self.stopOutput() }
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: (any Error)?) {
        queue.async {
            let usable = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
            self.finish(usable: usable, error: self.interruption ?? error)
        }
    }

    private func finish(usable: Bool, error: (any Error)?) {
        guard !finished else { return }
        finished = true
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if session?.isRunning == true { session?.stopRunning() }
        output = nil
        session = nil
        emit(.finished(usable: usable, error: error))
    }

    private func emit(_ event: Event) {
        Task { @MainActor [onEvent] in onEvent(event) }
    }
}

enum MediaCaptureError: LocalizedError {
    case videoUnavailable(MediaCaptureMode), videoDisconnected(MediaCaptureMode)
    case microphoneUnavailable, couldNotStart, noVideo, microphoneDisconnected

    var errorDescription: String? {
        switch self {
        case .videoUnavailable(.camera): "The selected camera is unavailable. Choose an available camera and try again."
        case .videoUnavailable(.device): "The selected device is unavailable. Connect and unlock it with a USB cable and try again."
        case .microphoneUnavailable: "The selected microphone is unavailable. Choose another microphone and try again."
        case .couldNotStart: "Kap2 could not start the selected recording inputs."
        case .noVideo: "The selected input did not produce a usable recording."
        case .videoDisconnected(.camera): "The camera disconnected during recording."
        case .videoDisconnected(.device): "The USB device disconnected during recording. Reconnect it before starting a new recording."
        case .microphoneDisconnected: "The microphone disconnected during recording."
        }
    }
}
