import AppKit
import ScreenCaptureKit

@_cdecl("kap2_start_agent_control")
@MainActor
func kap2StartAgentControl() {
    AgentControl.shared.start()
}

@MainActor
final class AgentControl {
    fileprivate static let shared: AgentControl = {
        let recorder = Recorder.shared
        return AgentControl(recordings: recorder.recordings, canStartRecording: { recorder.canStartAutomation })
    }()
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
    private let recordings: RecordingService
    private let canStartRecording: () -> Bool
    private let accessAllowed: @MainActor () -> Bool
    private lazy var exports = AgentExports()

    init(recordings: RecordingService, canStartRecording: @escaping () -> Bool,
         accessAllowed: @escaping @MainActor () -> Bool = { AgentControl.isEnabled }) {
        self.recordings = recordings
        self.canStartRecording = canStartRecording
        self.accessAllowed = accessAllowed
    }

    fileprivate func start() {
        guard server == nil else { return }
        do {
            server = try ControlServer { request in await AgentControl.shared.handle(request) }
        } catch {
            captureLog.error("Could not start the local agent connection: \(error.localizedDescription, privacy: .public)")
        }
    }

    func handle(_ request: ControlRequest) async -> ControlResponse {
        do {
            guard request.version == ControlRequest.protocolVersion else {
                throw ControlFailure("UNSUPPORTED_VERSION", "Use the executable from this version of Kap2.")
            }
            try checkAccess()
            switch request.command {
            case .targets:
                return ControlResponse(targets: try await targets())
            case .record:
                return ControlResponse(recording: try record(request))
            case .recording, .stop:
                guard let id = request.id else { throw ControlFailure("INVALID_REQUEST", "A recording ID is required.") }
                let current = try status(id)
                if request.command == .stop { recordings.stop(id) }
                return ControlResponse(recording: request.command == .stop ? try status(id) : current)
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

    private func record(_ request: ControlRequest) throws -> ControlRecording {
        guard let id = request.id, let targetID = request.targetID,
              let duration = request.durationSeconds, ControlRequest.recordingDurationSeconds.contains(duration) else {
            throw ControlFailure("INVALID_REQUEST", "Specify a window target and a duration from 1 to 60 seconds.")
        }
        let automation = AutomationRecording(targetID: targetID, durationSeconds: duration)
        if let existing = recordings.recovery.records[id] {
            guard existing.automation == automation else {
                throw ControlFailure("REQUEST_CONFLICT", "That request ID belongs to a different recording request.")
            }
            return try status(id)
        }
        guard canStartRecording() else {
            throw ControlFailure("BUSY", "Kap2 is selecting a source, recording, or saving.")
        }
        try checkScreenPermission()
        guard let target = windows[targetID], target.expiresAt > .now else {
            throw ControlFailure("TARGET_UNAVAILABLE", "List windows again and choose an available target.")
        }
        try recordings.start(.screen(.window(target.window), []), id: id, automation: automation)
        return try status(id)
    }

    private func status(_ id: UUID) throws -> ControlRecording {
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
