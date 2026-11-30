import AppKit
import AVFoundation
import ScreenCaptureKit
import OSLog

private let captureLog = Logger(subsystem: "com.bubkoo.kap2", category: "recording")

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

private struct AudioSources: OptionSet {
    let rawValue: Int32
    static let system = Self(rawValue: 1)
    static let microphone = Self(rawValue: 2)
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
    private let recovery = RecordingRecovery()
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
    private var session: Session?
    private var pluginCleanup: Task<Void, Never>?
    private let recent = RecentCaptureTarget()
    private var preparation: Task<Void, Never>?
    private var committingSelection = false
    private var quitWhenSaved = false

    private var recordingsDirectory: URL {
        URL.moviesDirectory.appending(path: "Kap2", directoryHint: .isDirectory)
    }

    func toggleMenuRecording(option: Bool = false, shortcut: Bool = false) {
        captureLog.info("action=menu-toggle")
        switch session?.phase {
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
        guard session == nil, !recovery.isSaving, preparation == nil, !quitWhenSaved else { return }
        preparation = Task {
            defer { preparation = nil; publishState() }
            await preparePicker()
        }
        publishState()
    }

    func chooseMedia(_ mode: MediaCaptureMode) {
        if let mediaPicker, mediaPicker.mode == mode { mediaPicker.present(); return }
        guard session == nil, !recovery.isSaving, preparation == nil, !quitWhenSaved else { return }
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
            self.confirmCapture(target, overlay: overlay)
        }
        self.picker = picker
        NSApp.activate(ignoringOtherApps: true)
        picker.show()
    }

    private func confirmCapture(_ target: CaptureTarget, overlay: RecordingSelectionOverlay?) {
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
            guard !Task.isCancelled, !recovery.isSaving else { return }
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
            guard !Task.isCancelled, !recovery.isSaving else { return }
            start(.media(target))
        }
        publishState()
    }

    private static func authorize(_ type: AVMediaType) async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: type)
        return status == .notDetermined ? await AVCaptureDevice.requestAccess(for: type) : status == .authorized
    }

    private func start(_ source: RecordingSource, overlay: RecordingSelectionOverlay? = nil) {
        let id = UUID()
        let date = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "-")
        let name = "Kap2-\(date)-\(id.uuidString.prefix(8)).mp4"
        let directory = recordingsDirectory
        do { try recovery.create(id: id, destination: directory.appending(path: name), capturing: true) }
        catch {
            overlay?.close()
            showAlert("Could not protect recording", detail: error.localizedDescription)
            publishState()
            return
        }
        let session = Session(id: id, source: source)
        session.overlay = overlay
        self.session = session
        startSegment(session)
    }

    func afterMenuTracking(_ action: @escaping @MainActor @Sendable () -> Void) {
        // AppKit tracks a menu in a nested run loop. Capture transitions wait for it to close.
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated { action() }
        }
    }

    private func startSegment(_ session: Session) {
        let segment = CaptureSegment()
        session.segment = segment
        publishState()
        watchTransition(session, segment: segment)
        session.startTask = Task {
            do {
                try await startCapture(session, segment: segment)
            } catch {
                guard self.session === session, session.segment === segment else { return }
                fail(session, error)
            }
        }
    }

    private func startCapture(_ session: Session, segment: CaptureSegment) async throws {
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
        guard let source = target.resolve(in: content) else {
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
            let services = KapPlugins.shared.enabledServices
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
        let delegate = CaptureDelegate(sessionID: sessionID, segmentID: segmentID)
        let stream = SCStream(filter: filter, configuration: config, delegate: delegate)
        try writer.attach(to: stream)
        try await writer.prepare()
        guard self.session === session, session.segment === segment, !session.isClosing else {
            writer.cancelBeforeCapture()
            return
        }

        if let rect { session.overlay?.update(area: rect) }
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

    func stop() {
        guard let session else {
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
        beginStopping(session)
    }

    func discardRecording() {
        guard let session, session.phase == .recording || session.phase == .paused,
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
        guard alert.runModal() == .alertSecondButtonReturn, self.session === session,
              session.phase == .recording || session.phase == .paused else { return }
        session.discardRequested = true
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

    func outputStarted(_ sessionID: UUID, _ segmentID: UUID, frameRate: Int? = nil) {
        guard let (session, segment) = current(sessionID, segmentID),
              segment.completion.outputPending else { return }
        if session.phase == .starting, let frameRate { session.frameRate = frameRate }
        segment.outputStarted = true
        if session.isClosing {
            requestStop(session, segment: segment)
        } else if session.phase == .starting || session.phase == .resuming {
            if session.phase == .starting, case let .screen(target, _) = session.source {
                recent.remember(target)
                startPluginHooks(session)
            }
            session.watchdog?.cancel()
            _ = transition(session, to: .recording)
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
            do { try recovery.discardCapture(session.id) }
            catch {
                quitWhenSaved = false
                recovery.report(session.id, "Could not discard the recording. " + error.localizedDescription)
                showRecovery()
            }
            release(session, stopPlugins: false)
            if quitWhenSaved {
                quitWhenSaved = false
                quit()
            }
            return
        }
        release(session, stopPlugins: false)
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
            session.hideOverlay()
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

    private func release(_ session: Session, stopPlugins: Bool = true) {
        session.hideOverlay()
        session.watchdog?.cancel()
        if session.segment == nil { session.startTask?.cancel() }
        if stopPlugins { stopPluginHooks(session) }
        self.session = nil
        recovery.endCapture(session.id)
        publishState()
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
        if phase == .stopping { session.hideOverlay() }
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
                if quitWhenSaved { quit() }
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
        publishState()
        if recovery.hasInterruptedRecordings || !recovery.loadIssues.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.showRecovery() }
        }
    }

    private func addToHistory(_ url: URL, recording id: UUID) {
        let library = RecordingLibrary.shared
        do {
            try library.register(url, frameRate: recovery.records[id]?.captureFrameRate)
            try library.flush()
            try recovery.acknowledgeHistory(id)
        } catch {
            library.report(error)
        }
    }

    private func publishState() {
        let status: RecorderStatus
        if recovery.isSaving { status = recovery.stalled.isEmpty ? .saving : .saveDelayed }
        else if let session {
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
        } else if committingSelection { status = .starting }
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
        else if !committingSelection { cancelPreparation() }
    }
    var recordedTimecode: String {
        let elapsed = (session?.elapsed ?? .zero).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        return VideoTimecode.format(seconds, frameRate: session?.frameRate ?? VideoTimecode.defaultFrameRate)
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

private enum RecordingSource {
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
    var overlay: RecordingSelectionOverlay?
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

    func hideOverlay() {
        overlay?.close()
        overlay = nil
    }

    init(id: UUID, source: RecordingSource) {
        self.id = id
        self.source = source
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
    private let sessionID: UUID
    private let segmentID: UUID

    init(sessionID: UUID, segmentID: UUID) {
        self.sessionID = sessionID
        self.segmentID = segmentID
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
