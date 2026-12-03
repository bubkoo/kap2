import AppKit
import ScreenCaptureKit

@_cdecl("kap2_start_agent_control")
@MainActor
func kap2StartAgentControl() {
    AgentControl.shared.start()
}

@MainActor
final class AgentControl {
    static let shared = AgentControl(recordings: { Recorder.shared.recordings },
                                     accessAllowed: { AgentControl.isEnabled })
    private static let accessKey = "allowLocalAgentAccess"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: accessKey) }
        set { UserDefaults.standard.set(newValue, forKey: accessKey) }
    }

    private struct ListedWindow {
        let window: WindowCaptureTarget
        let expiresAt: ContinuousClock.Instant
    }

    private var windows: [UUID: ListedWindow] = [:]
    private var server: ControlServer?
    private lazy var exports = AgentExports()
    private let recordings: @MainActor () -> RecordingService
    private let accessAllowed: @MainActor () -> Bool

    init(recordings: @escaping @MainActor () -> RecordingService,
         accessAllowed: @escaping @MainActor () -> Bool) {
        self.recordings = recordings
        self.accessAllowed = accessAllowed
    }

    func start() {
        guard server == nil else { return }
        do {
            server = try ControlServer { request in await AgentControl.shared.handle(request) }
        } catch {
            captureLog.error("Could not start the local agent connection: \(error.localizedDescription, privacy: .public)")
        }
    }

    func handle(_ request: ControlRequest) async -> ControlResponse {
        do {
            guard request.version == 1 else {
                throw ControlFailure("UNSUPPORTED_VERSION", "Use the executable from this version of Kap2.")
            }
            try checkAccess()
            let recordings = recordings()
            switch request.command {
            case .targets:
                return ControlResponse(targets: try await targets())
            case .record:
                return ControlResponse(recording: try record(request, using: recordings))
            case .recording, .stop:
                guard let id = request.id else { throw ControlFailure("INVALID_REQUEST", "A recording ID is required.") }
                let current = try status(id, in: recordings)
                if request.command == .stop { recordings.stop(id) }
                return ControlResponse(recording: request.command == .stop ? try status(id, in: recordings) : current)
            case .export:
                guard let id = request.id, let options = request.exportOptions else {
                    throw ControlFailure("INVALID_REQUEST", "An export ID and export options are required.")
                }
                return ControlResponse(export: try exports.start(id, options: options, recordings: recordings))
            case .exportStatus, .cancelExport:
                guard let id = request.id else { throw ControlFailure("INVALID_REQUEST", "An export ID is required.") }
                let result = try exports.status(id)
                if request.command == .cancelExport { exports.cancel(id) }
                return ControlResponse(export: result)
            }
        } catch let failure as ControlFailure {
            return ControlResponse(error: failure)
        } catch {
            return ControlResponse(error: ControlFailure("OPERATION_FAILED", error.localizedDescription))
        }
    }

    private func checkAccess() throws {
        guard accessAllowed() else {
            throw ControlFailure("AGENT_ACCESS_DISABLED", "Turn on Allow Local Agent Access in the Kap2 menu.")
        }
    }

    private func checkScreenPermission() throws {
        guard RecordingPermission.screen.isGranted else {
            throw ControlFailure("PERMISSION_REQUIRED", "Allow Kap2 in Screen & System Audio Recording in System Settings.")
        }
    }

    private func targets() async throws -> [ControlWindow] {
        try checkScreenPermission()
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try checkAccess()
        let now = ContinuousClock.now
        let expires = now.advanced(by: .seconds(120))
        let previous = windows.reduce(into: [WindowCaptureTarget: UUID]()) { ids, entry in
            if entry.value.expiresAt > now { ids[entry.value.window] = entry.key }
        }
        windows.removeAll(keepingCapacity: true)
        return content.windows.compactMap { window in
            guard WindowCaptureTarget.isRecordable(window), let owner = window.owningApplication else { return nil }
            let target = WindowCaptureTarget(id: window.windowID, owner: owner.processID, title: window.title)
            let id = previous[target] ?? UUID()
            windows[id] = ListedWindow(window: target, expiresAt: expires)
            return ControlWindow(targetID: id, application: owner.applicationName, title: window.title,
                                 width: Int(window.frame.width), height: Int(window.frame.height))
        }
    }

    private func record(_ request: ControlRequest, using recordings: RecordingService) throws -> ControlRecording {
        guard let id = request.id, let targetID = request.targetID,
              let duration = request.durationSeconds, (1...60).contains(duration) else {
            throw ControlFailure("INVALID_REQUEST", "Specify a window target and a duration from 1 to 60 seconds.")
        }
        let automation = AutomationRecording(targetID: targetID, durationSeconds: duration)
        if let existing = recordings.recovery.records[id] {
            guard existing.automation == automation else {
                throw ControlFailure("REQUEST_CONFLICT", "That request ID belongs to a different recording request.")
            }
            return try status(id, in: recordings)
        }
        guard Recorder.shared.canStartAutomation else {
            throw ControlFailure("BUSY", "Kap2 is selecting a source, recording, or saving.")
        }
        try checkScreenPermission()
        guard let target = windows[targetID], target.expiresAt > .now else {
            throw ControlFailure("TARGET_UNAVAILABLE", "List windows again and choose an available target.")
        }
        try recordings.start(.screen(.window(target.window), []), id: id, automation: automation)
        return try status(id, in: recordings)
    }

    private func status(_ id: UUID, in recordings: RecordingService) throws -> ControlRecording {
        guard let record = recordings.recovery.records[id], let automation = record.automation else {
            throw ControlFailure("RECORDING_NOT_FOUND", "There is no agent recording with this ID.")
        }
        var state = ControlRecording(recordingID: id, state: record.phase.rawValue,
                                     requestedDurationSeconds: automation.durationSeconds, issue: record.issue,
                                     errorCode: record.automationFailureCode)
        if let output = record.output {
            guard (try? RecoveryFileStamp(output.url)) == output.stamp else {
                throw ControlFailure("ASSET_UNAVAILABLE", "The saved recording is no longer at its original path.")
            }
            state.path = output.url.path
            state.assetID = record.assetID
            if record.assetID == nil {
                state.issue = state.issue ?? "The file is saved. Recording History has not indexed it yet."
                state.errorCode = "INDEX_PENDING"
            }
        }
        return state
    }
}

private final class ControlServer: @unchecked Sendable {
    private let source: DispatchSourceRead
    private let workers = DispatchQueue(label: "com.bubkoo.kap2.agent-requests", attributes: .concurrent)
    private let capacity = DispatchSemaphore(value: 8)
    private let handler: @MainActor @Sendable (ControlRequest) async -> ControlResponse

    init(handler: @escaping @MainActor @Sendable (ControlRequest) async -> ControlResponse) throws {
        let listener = try ControlSocket.listen()
        self.handler = handler
        source = DispatchSource.makeReadSource(fileDescriptor: listener.fd,
            queue: DispatchQueue(label: "com.bubkoo.kap2.agent-listener"))
        source.setEventHandler { [weak self] in self?.acceptConnections(listener.fd) }
        source.setCancelHandler {
            close(listener.fd)
            unlink(listener.path)
            close(listener.lock)
        }
        source.activate()
    }

    deinit { source.cancel() }

    private func acceptConnections(_ listener: Int32) {
        while true {
            let fd = accept(listener, nil, nil)
            if fd < 0 && errno == EINTR { continue }
            guard fd >= 0 else { return }
            guard capacity.wait(timeout: .now()) == .success else { close(fd); continue }
            workers.async { [self] in readRequest(fd) }
        }
    }

    private func readRequest(_ fd: Int32) {
        do {
            try ControlSocket.configure(fd)
            try ControlSocket.verifyPeer(fd)
        } catch {
            close(fd)
            capacity.signal()
            return
        }
        do {
            let request = try ControlSocket.receive(ControlRequest.self, from: fd)
            Task {
                let response = await handler(request)
                workers.async { [self] in finish(fd, response) }
            }
        } catch {
            finish(fd, ControlResponse(error: ControlFailure("INVALID_REQUEST", "Could not read the control request.")))
        }
    }

    private func finish(_ fd: Int32, _ response: ControlResponse) {
        defer { close(fd); capacity.signal() }
        try? ControlSocket.send(response, to: fd)
    }
}
