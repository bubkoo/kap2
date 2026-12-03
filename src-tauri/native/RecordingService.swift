import AVFoundation
import OSLog
import ScreenCaptureKit

let captureLog = Logger(subsystem: "com.bubkoo.kap2", category: "recording")

struct AudioSources: OptionSet {
    let rawValue: Int32
    static let system = Self(rawValue: 1)
    static let microphone = Self(rawValue: 2)
}

@MainActor
final class RecordingService {
    struct Activity {
        let id: UUID
        let phase: RecoveryRecording.Phase
        let delayed: Bool
        let elapsed: Duration
        let frameRate: Int
    }

    enum Event {
        case changed
        case startedTarget(CaptureTarget)
        case adjustSelection(CGRect)
        case hideSelection
        case attention
        case saved(UUID, URL)
        case failed(UUID, capture: Bool)
        case discarded
    }

    typealias CaptureStarter = (UUID, UUID, URL) throws -> Void

    let recovery: RecordingRecovery
    let recordingsDirectory: URL
    private let captureStarter: CaptureStarter?
    var onEvent: ((Event) -> Void)?
    private var session: Session?
    private var pluginCleanup: Task<Void, Never>?
    private var recoveryInitialized = false

    var active: Activity? {
        session.map { Activity(id: $0.id, phase: $0.phase, delayed: $0.delayed, elapsed: $0.elapsed, frameRate: $0.frameRate) }
    }

    init() {
        recovery = RecordingRecovery()
        recordingsDirectory = RecordingLibrary.recordingsDirectory
        captureStarter = nil
    }

    init(recovery: RecordingRecovery, recordingsDirectory: URL, captureStarter: @escaping CaptureStarter) {
        self.recovery = recovery
        self.recordingsDirectory = recordingsDirectory
        self.captureStarter = captureStarter
    }

    @discardableResult
    func start(_ source: RecordingSource, id: UUID = UUID(), automation: AutomationRecording? = nil) throws -> UUID {
        guard session == nil, !recovery.isSaving else { throw RecoveryError.busy }
        let date = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "-")
        let name = "Kap2-\(date)-\(id.uuidString.prefix(8)).mp4"
        try recovery.create(id: id, destination: recordingsDirectory.appending(path: name), capturing: true,
                            automation: automation)
        let session = Session(id: id, source: source, automation: automation)
        self.session = session
        startSegment(session)
        return id
    }

    func stop(_ id: UUID) {
        guard let session, session.id == id, session.phase != .stopping, session.phase != .failed else { return }
        beginStopping(session)
    }

    func discard(_ id: UUID) {
        guard let session, session.id == id, session.phase == .recording || session.phase == .paused else { return }
        session.discardRequested = true
        beginStopping(session)
    }

    private func startSegment(_ session: Session) {
        let segment = CaptureSegment()
        session.segment = segment
        onEvent?(.changed)
        watchTransition(session, segment: segment)
        session.startTask = Task {
            guard self.session === session, session.segment === segment, !session.isClosing else { return }
            do {
                try await startCapture(session, segment: segment)
            } catch {
                guard self.session === session, session.segment === segment else { return }
                fail(session, error)
            }
        }
    }

    private func startCapture(_ session: Session, segment: CaptureSegment) async throws {
        if let captureStarter {
            let url = try recovery.beginPart(session.id)
            segment.url = url
            segment.completion.outputPending = true
            do { try captureStarter(session.id, segment.id, url) }
            catch {
                segment.completion.outputPending = false
                throw error
            }
            return
        }
        switch session.source {
        case let .screen(target, audio):
            try await startScreenCapture(session, segment: segment, target: target, audio: audio)
        case let .media(target):
            try startMediaCapture(session, segment: segment, target: target)
        }
    }

    private func startScreenCapture(_ session: Session, segment: CaptureSegment,
                                    target: CaptureTarget, audio: AudioSources) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard self.session === session, session.segment === segment else { return }
        guard session.phase == .starting || session.phase == .resuming else { return }
        guard let source = target.resolve(in: content, requireSameTitle: session.automation != nil) else {
            switch target {
            case .display: throw CaptureError.displayUnavailable
            case .window: throw CaptureError.windowUnavailable
            }
        }
        let filter: SCContentFilter
        let config = SCStreamConfiguration()
        var rect: CGRect?
        let display: SCDisplay?
        switch source {
        case let .display(selected, selection):
            let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            filter = SCContentFilter(display: selected, excludingApplications: ownApps, exceptingWindows: [])
            display = selected
            rect = selection
        case let .window(window):
            filter = SCContentFilter(desktopIndependentWindow: window)
            config.ignoreShadowsSingleWindow = true
            display = nil
            rect = nil
        }
        let bounds = CGRect(origin: .zero, size: display?.frame.size ?? filter.contentRect.size)
        if session.phase == .starting {
            let settings = AppOptions.shared
            let selection = rect ?? bounds
            let apertureArea = ["x": selection.minX, "y": bounds.height - selection.maxY,
                                "width": selection.width, "height": selection.height]
            session.pluginOptions = ["fps": Double(settings.captureFPS), "cropArea": apertureArea, "showCursor": settings.showCursor,
                                     "highlightClicks": settings.highlightClicks, "screenId": display?.displayID ?? CGMainDisplayID()]
            if audio.contains(.microphone) {
                session.pluginOptions["audioDeviceId"] = settings.currentMicrophoneID()
            }
            let services = session.automation == nil ? KapPlugins.shared.enabledServices : []
            if !services.isEmpty {
                await pluginCleanup?.value
                guard self.session === session, session.phase == .starting else { return }
            }
            for service in services {
                try recovery.setPluginState(session.id, service: service.id, data: Data("{}".utf8))
                session.plugins.append(service)
                do {
                    let result = try await KapPlugins.shared.record(service, hook: "willStartRecording",
                        session: session.id, options: session.pluginOptions)
                    guard self.session === session, session.phase == .starting else { return }
                    session.pluginOptions = result["apertureOptions"] as? [String: Any] ?? session.pluginOptions
                    try persistPluginState(result, service: service, session: session.id)
                    try applyPluginName(result, session: session.id)
                } catch {
                    guard !Task.isCancelled else { return }
                    captureLog.error("Recording plugin \(service.title, privacy: .public) failed to prepare.")
                }
            }
        }
        let options = session.pluginOptions
        if display != nil, let area = options["cropArea"] as? [String: Double],
           let x = area["x"], let y = area["y"], let width = area["width"], let height = area["height"],
           [x, y, width, height].allSatisfy(\.isFinite) {
            let candidate = CGRect(x: x, y: bounds.height - (y + height), width: width, height: height)
            if candidate != bounds, (rect ?? bounds).contains(candidate), AreaGeometry.isRecordable(candidate) { rect = candidate }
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
        let requestedFPS = min(60, max(1, options["fps"] as? Double ?? 30))
        config.minimumFrameInterval = CMTime(seconds: 1 / requestedFPS, preferredTimescale: 60_000)
        config.showsCursor = options["showCursor"] as? Bool ?? true
        config.showMouseClicks = options["highlightClicks"] as? Bool == true
        config.pixelFormat = config.showMouseClicks ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.queueDepth = max(5, config.queueDepth)
        config.capturesAudio = audio.contains(.system)
        config.captureMicrophone = audio.contains(.microphone)
        if config.captureMicrophone, let id = options["audioDeviceId"] as? String,
           MediaInputs.microphones.contains(where: { $0.uniqueID == id }) {
            config.microphoneCaptureDeviceID = id
        }
        config.excludesCurrentProcessAudio = true

        if session.phase == .starting {
            session.frameRate = VideoTimecode.nominalRate(requestedFPS)
            try recovery.setCaptureFrameRate(session.frameRate, for: session.id)
        }
        let url = try recovery.beginPart(session.id, fragmented: true)
        let sessionID = session.id
        let segmentID = segment.id
        let writer = try ScreenRecordingWriter(url: url, width: config.width, height: config.height,
            frameDuration: config.minimumFrameInterval, prefersHEVC: options["videoCodec"] as? String == "hevc",
            systemAudio: config.capturesAudio, microphone: config.captureMicrophone) { [weak self] event in
            guard let self else { return }
            switch event {
            case .started: outputStarted(sessionID, segmentID)
            case let .finished(error):
                if let error { captureFailed(sessionID, segmentID, error) }
                else { outputFinished(sessionID, segmentID) }
            }
        }
        let delegate = CaptureDelegate { [weak self] error in
            self?.streamStopped(sessionID, segmentID, error)
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: delegate)
        try writer.attach(to: stream)
        try await writer.prepare()
        guard self.session === session, session.segment === segment, !session.isClosing else {
            writer.cancelBeforeCapture()
            return
        }

        if let rect { onEvent?(.adjustSelection(rect)) }
        segment.stream = stream
        segment.delegate = delegate
        segment.writer = writer
        segment.url = url
        segment.completion.outputPending = true
        do {
            try await stream.startCapture()
        } catch {
            guard self.session === session, session.segment === segment else { return }
            segment.startReturned = true
            completeStoppedStream(session, segment: segment)
            throw error
        }
        guard self.session === session, session.segment === segment else { return }
        segment.startReturned = true
        if session.isClosing { requestStop(session, segment: segment) }
    }

    private func startMediaCapture(_ session: Session, segment: CaptureSegment, target: MediaCaptureTarget) throws {
        guard self.session === session, session.segment === segment,
              session.phase == .starting || session.phase == .resuming else { return }
        let url = try recovery.beginPart(session.id, format: .mov)
        let sessionID = session.id
        let segmentID = segment.id
        let capture = MediaCapture { [weak self] event in
            guard let self else { return }
            switch event {
            case let .started(frameRate): outputStarted(sessionID, segmentID, frameRate: frameRate)
            case let .finished(usable, error):
                guard let (_, segment) = current(sessionID, segmentID) else { return }
                segment.completion.streamStopped = true
                if usable { outputFinished(sessionID, segmentID, error: error) }
                else { captureFailed(sessionID, segmentID, error ?? MediaCaptureError.noVideo) }
            }
        }
        segment.media = capture
        segment.url = url
        segment.completion.outputPending = true
        capture.start(target, to: url)
    }

    func togglePause() {
        guard let session else { return }
        switch session.phase {
        case .recording:
            guard let segment = session.segment, transition(session, to: .pausing) else { return }
            // Close the current file before pausing so its frames survive an interruption.
            watchTransition(session, segment: segment)
            requestStop(session, segment: segment)
        case .paused:
            if transition(session, to: .resuming) { startSegment(session) }
        default:
            break
        }
    }

    private func beginStopping(_ session: Session) {
        guard transition(session, to: .stopping) else { return }
        guard let segment = session.segment else { saveRecording(session); return }
        watchTransition(session, segment: segment)
        requestStop(session, segment: segment)
    }

    private func requestStop(_ session: Session, segment: CaptureSegment) {
        guard session.isClosing else { return }
        if let media = segment.media, !segment.completion.streamStopped {
            guard !segment.stopIssued else { return }
            segment.stopIssued = true
            media.stop()
            return
        }
        if segment.stream == nil { segment.completion.streamStopped = true }
        if segment.completion.streamStopped {
            finishSegment(session, segment: segment)
            return
        }
        guard let stream = segment.stream, !segment.stopIssued, segment.startReturned || segment.outputStarted else { return }
        segment.stopIssued = true
        if let clock = stream.synchronizationClock {
            let time = CMClockGetTime(clock)
            if time.isNumeric { segment.endTime = time }
        }
        captureLog.info("capture-stop-request phase=\(session.phase.rawValue, privacy: .public)")
        Task {
            do {
                try await stream.stopCapture()
                guard self.session === session, session.segment === segment else { return }
                completeStoppedStream(session, segment: segment)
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

    private func completeStoppedStream(_ session: Session, segment: CaptureSegment) {
        guard !segment.completion.streamStopped else { return }
        segment.completion.streamStopped = true
        segment.writer?.finish(at: segment.endTime)
        finishSegment(session, segment: segment)
    }

    private func watchTransition(_ session: Session, segment: CaptureSegment?) {
        session.watchdog?.cancel()
        session.watchdog = Task { [weak self, weak session, weak segment] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, let session,
                  self.session === session, session.segment === segment,
                  session.phase != .recording, session.phase != .paused else { return }
            session.delayed = true
            let message = switch session.phase {
            case .starting, .resuming: L10n.Message("recording.delay.start")
            case .pausing: L10n.Message("recording.delay.pause")
            default: L10n.Message("recording.delay.stop")
            }
            let issues = (self.recovery.records[session.id]?.issueMessages ?? []) + [message]
            do { try self.recovery.setPhase(session.id, session.phase, issues: issues) }
            catch { self.recovery.report(session.id, issues + [.init("common.verbatim", error: error)]) }
            self.onEvent?(.changed)
            self.onEvent?(.attention)
        }
    }

    private func current(_ sessionID: UUID, _ segmentID: UUID) -> (Session, CaptureSegment)? {
        guard let session, session.id == sessionID, let segment = session.segment,
              segment.id == segmentID else { return nil }
        return (session, segment)
    }

    func outputStarted(_ sessionID: UUID, _ segmentID: UUID, frameRate: Int? = nil) {
        guard let (session, segment) = current(sessionID, segmentID),
              segment.completion.outputPending else { return }
        if session.phase == .starting, let frameRate { session.frameRate = frameRate }
        segment.outputStarted = true
        if session.isClosing {
            requestStop(session, segment: segment)
        } else if session.phase == .starting || session.phase == .resuming {
            let firstSegment = session.phase == .starting
            if firstSegment, session.automation == nil, case let .screen(target, _) = session.source {
                onEvent?(.startedTarget(target))
                startPluginHooks(session)
            }
            session.watchdog?.cancel()
            if transition(session, to: .recording), firstSegment, let automation = session.automation {
                let deadline = ContinuousClock.now.advanced(by: .seconds(automation.durationSeconds))
                session.autoStop = Task { [weak self] in
                    do { try await ContinuousClock().sleep(until: deadline) } catch { return }
                    self?.stop(sessionID)
                }
            }
        }
    }

    func outputFinished(_ sessionID: UUID, _ segmentID: UUID, error: (any Error)? = nil) {
        guard let (session, segment) = current(sessionID, segmentID),
              segment.completion.outputPending, let url = segment.url else { return }
        captureLog.info("output-finished phase=\(session.phase.rawValue, privacy: .public)")
        segment.completion.outputPending = false
        do { try recovery.finishPart(session.id, url: url) }
        catch { fail(session, error); return }
        if let error { fail(session, error) }
        else if session.isClosing { finishSegment(session, segment: segment) }
        else { beginStopping(session) }
    }

    func streamStopped(_ sessionID: UUID, _ segmentID: UUID, _ error: any Error) {
        guard let (session, segment) = current(sessionID, segmentID) else { return }
        guard !segment.completion.streamStopped else { return }
        let failure = error as NSError
        captureLog.info("stream-ended phase=\(session.phase.rawValue, privacy: .public) code=\(failure.code)")
        completeStoppedStream(session, segment: segment)
        if failure.domain == SCStreamErrorDomain,
           [SCStreamError.Code.userStopped.rawValue, SCStreamError.Code.systemStoppedStream.rawValue].contains(failure.code) {
            if !session.isClosing { beginStopping(session) }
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
        session.startTask?.cancel()
        guard let hooks = stopPluginHooks(session, applyName: !session.discardRequested) else {
            publishRecording(session)
            return
        }
        // A stop hook can still name the recording. Keep the capture lease until
        // its result has been written to the recovery journal.
        watchTransition(session, segment: nil)
        Task {
            await hooks.value
            guard self.session === session else { return }
            publishRecording(session)
        }
    }

    private func publishRecording(_ session: Session) {
        if session.discardRequested {
            do {
                try recovery.discardCapture(session.id)
                release(session, stopPlugins: false)
                onEvent?(.discarded)
            } catch {
                recovery.report(session.id, [.init("recording.discardFailed", error: error)])
                release(session, stopPlugins: false)
                onEvent?(.failed(session.id, capture: false))
            }
            return
        }
        release(session, stopPlugins: false)
        do { try recovery.save(session.id) }
        catch {
            recovery.report(session.id, [.init("recovery.saveFailed", error: error)])
            onEvent?(.failed(session.id, capture: false))
        }
    }

    private func fail(_ session: Session, _ error: any Error) {
        guard self.session === session else { return }
        if session.phase != .failed {
            session.phase = .failed
            onEvent?(.hideSelection)
            let code = error is CaptureError ? "TARGET_UNAVAILABLE" : "CAPTURE_FAILED"
            recovery.report(session.id, [.init("recording.captureFailed", error: error)],
                            automationCode: session.automation == nil ? nil : code)
            onEvent?(.failed(session.id, capture: true))
            if let segment = session.segment {
                watchTransition(session, segment: segment)
                requestStop(session, segment: segment)
            } else {
                release(session)
            }
        } else if let segment = session.segment {
            finishSegment(session, segment: segment)
        }
        onEvent?(.changed)
    }

    private func release(_ session: Session, stopPlugins: Bool = true) {
        onEvent?(.hideSelection)
        session.watchdog?.cancel()
        session.autoStop?.cancel()
        if session.segment == nil { session.startTask?.cancel() }
        if stopPlugins { stopPluginHooks(session) }
        self.session = nil
        recovery.endCapture(session.id)
        onEvent?(.changed)
    }

    private func pluginDestination(_ name: String, id: UUID) -> URL? {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
        let clean = name.components(separatedBy: forbidden).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return recordingsDirectory.appending(path: "\(String(clean.prefix(80)))-\(id.uuidString.prefix(8)).mp4")
    }

    private func applyPluginName(_ result: [String: Any], session: UUID) throws {
        guard let name = result["name"] as? String, let destination = pluginDestination(name, id: session) else { return }
        try recovery.setCaptureDestination(destination, for: session)
    }

    private func persistPluginState(_ result: [String: Any], service: KapPluginService, session: UUID) throws {
        let state = result["persistedState"] as? [String: Any] ?? [:]
        try recovery.setPluginState(session, service: service.id, data: JSONSerialization.data(withJSONObject: state))
    }

    private func startPluginHooks(_ session: Session) {
        guard !session.plugins.isEmpty else { return }
        session.pluginTask = Task {
            for service in session.plugins {
                do {
                    let result = try await KapPlugins.shared.record(service, hook: "didStartRecording",
                        session: session.id, options: session.pluginOptions)
                    try persistPluginState(result, service: service, session: session.id)
                } catch {
                    captureLog.error("Recording plugin \(service.title, privacy: .public) failed at start.")
                }
            }
        }
    }

    @discardableResult
    private func stopPluginHooks(_ session: Session, applyName: Bool = false) -> Task<Void, Never>? {
        guard !session.plugins.isEmpty else { return nil }
        let hooks = Task {
            await session.pluginTask?.value
            for service in session.plugins.reversed() {
                do {
                    let result = try await KapPlugins.shared.record(service, hook: "didStopRecording",
                        session: session.id, options: session.pluginOptions)
                    if applyName { try applyPluginName(result, session: session.id) }
                    try recovery.setPluginState(session.id, service: service.id, data: nil)
                } catch {
                    captureLog.error("Recording plugin \(service.title, privacy: .public) failed at stop.")
                }
            }
            await KapPlugins.shared.forgetRecording(session.id)
        }
        pluginCleanup = hooks
        return hooks
    }

    private func transition(_ session: Session, to phase: RecoveryRecording.Phase) -> Bool {
        session.phase = phase
        if phase == .stopping { onEvent?(.hideSelection) }
        session.delayed = false
        do {
            try recovery.setPhase(session.id, phase)
            onEvent?(.changed)
            return true
        } catch {
            fail(session, error)
            return false
        }
    }

    func initializeRecovery() {
        guard !recoveryInitialized else { return }
        recoveryInitialized = true
        recovery.onActivity = { [weak self] in self?.onEvent?(.changed) }
        recovery.onAttention = { [weak self] in self?.onEvent?(.attention) }
        recovery.onSettled = { [weak self] id, result in
            guard let self else { return }
            switch result {
            case .success(let url):
                addToHistory(url, recording: id)
                onEvent?(.saved(id, url))
            case .failure:
                onEvent?(.failed(id, capture: false))
            }
        }
        for record in recovery.pendingHistory {
            if let output = record.output, (try? RecoveryFileStamp(output.url)) == output.stamp {
                addToHistory(output.url, recording: record.id)
            }
        }
        if !recovery.pendingPluginCleanup.isEmpty {
            pluginCleanup = Task {
                for record in recovery.pendingPluginCleanup {
                    for (id, data) in record.pluginStates ?? [:] {
                        guard let service = KapPlugins.shared.service(id, kind: .record) else { continue }
                        do {
                            let state = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                            _ = try await KapPlugins.shared.record(service, hook: "cleanUp", session: record.id,
                                                                  options: [:], persistedState: state)
                            try recovery.setPluginState(record.id, service: id, data: nil)
                        } catch {
                            captureLog.error("Recording plugin \(service.title, privacy: .public) failed to recover.")
                        }
                    }
                }
            }
        }
        onEvent?(.changed)
        if recovery.hasInterruptedRecordings || !recovery.loadIssues.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.onEvent?(.attention) }
        }
    }

    private func addToHistory(_ url: URL, recording id: UUID) {
        let library = RecordingLibrary.shared
        do {
            let entry = try library.register(url, frameRate: recovery.records[id]?.captureFrameRate)
            try library.flush()
            try recovery.acknowledgeHistory(id, assetID: entry.id)
        } catch {
            library.report(error)
        }
    }
}

enum RecordingSource {
    case screen(CaptureTarget, AudioSources)
    case media(MediaCaptureTarget)
}

@MainActor
private final class Session {
    let id: UUID
    let source: RecordingSource
    var frameRate = VideoTimecode.defaultFrameRate
    var pixelSize: (Int, Int)?
    var segment: CaptureSegment?
    let automation: AutomationRecording?
    var autoStop: Task<Void, Never>?
    var watchdog: Task<Void, Never>?
    var startTask: Task<Void, Never>?
    var pluginTask: Task<Void, Never>?
    var plugins: [KapPluginService] = []
    var pluginOptions: [String: Any] = [:]
    var delayed = false
    var discardRequested = false
    private var beganRecording: ContinuousClock.Instant?
    private var completedDuration = Duration.zero
    var elapsed: Duration { completedDuration + (beganRecording.map { $0.duration(to: .now) } ?? .zero) }
    var phase = RecoveryRecording.Phase.starting {
        didSet {
            if phase == .recording { beganRecording = .now }
            else if let beganRecording {
                completedDuration += beganRecording.duration(to: .now)
                self.beganRecording = nil
            }
            captureLog.info("session=\(self.id.uuidString, privacy: .public) phase=\(self.phase.rawValue, privacy: .public)")
        }
    }

    var isClosing: Bool { phase == .pausing || phase == .stopping || phase == .failed }

    init(id: UUID, source: RecordingSource, automation: AutomationRecording?) {
        self.id = id
        self.source = source
        self.automation = automation
    }
}

@MainActor
private final class CaptureSegment {
    let id = UUID()
    var stream: SCStream?
    var media: MediaCapture?
    // Keep both objects alive until the stream and writer finish independently.
    var writer: ScreenRecordingWriter?
    var delegate: CaptureDelegate?
    var url: URL?
    var completion = CaptureCompletion()
    var startReturned = false
    var outputStarted = false
    var stopIssued = false
    var endTime: CMTime?
}

private final class CaptureDelegate: NSObject, SCStreamDelegate {
    private let onStop: @MainActor @Sendable (any Error) -> Void

    init(onStop: @escaping @MainActor @Sendable (any Error) -> Void) {
        self.onStop = onStop
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor [onStop] in onStop(error) }
    }
}

private enum CaptureError: Kap2DisplayError {
    case displayUnavailable
    case windowUnavailable

    var localizationKey: String {
        switch self {
        case .windowUnavailable: "recording.error.windowUnavailable"
        case .displayUnavailable: "recording.error.displayUnavailable"
        }
    }
}
