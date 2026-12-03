import Foundation

struct ControlRequest: Codable, Sendable {
    static let protocolVersion = 1
    static let recordingDurationSeconds = 1...60

    enum Command: String, CaseIterable, Codable, Sendable {
        case targets, record, recording, stop, export
        case exportStatus = "export_status"
        case cancelExport = "cancel_export"
    }

    var version = ControlRequest.protocolVersion
    let command: Command
    var id: UUID?
    var targetID: UUID?
    var durationSeconds: Int?
    var exportOptions: ControlExportOptions?

    enum CodingKeys: String, CodingKey {
        case version, command, id
        case targetID = "target_id"
        case durationSeconds = "duration_seconds"
        case exportOptions = "export_options"
    }
}

struct ControlExportOptions: Codable, Equatable, Sendable {
    enum Format: String, CaseIterable, Codable, Sendable { case mp4, gif }

    let assetID: UUID
    let format: Format
    let startMS: Int
    let endMS: Int?

    enum CodingKeys: String, CodingKey {
        case assetID = "asset_id"
        case format
        case startMS = "start_ms"
        case endMS = "end_ms"
    }
}

struct ControlExport: Codable, Sendable {
    let jobID: UUID
    let assetID: UUID
    let state: String
    let format: ControlExportOptions.Format
    var path: String?
    var issue: String?
    var errorCode: String?

    enum CodingKeys: String, CodingKey {
        case jobID = "job_id"
        case assetID = "asset_id"
        case state, format, path, issue
        case errorCode = "error_code"
    }
}

struct ControlWindow: Codable, Sendable {
    let targetID: UUID
    let application: String
    let title: String?
    let width: Int
    let height: Int

    enum CodingKeys: String, CodingKey {
        case targetID = "target_id"
        case application, title, width, height
    }
}

struct ControlRecording: Codable, Sendable {
    let recordingID: UUID
    let state: String
    let requestedDurationSeconds: Int
    var assetID: UUID?
    var path: String?
    var issue: String?
    var errorCode: String?

    enum CodingKeys: String, CodingKey {
        case recordingID = "recording_id"
        case state
        case requestedDurationSeconds = "requested_duration_seconds"
        case assetID = "asset_id"
        case path, issue
        case errorCode = "error_code"
    }
}

struct ControlFailure: Error, LocalizedError, Codable, Sendable {
    let code: String
    let message: String

    var errorDescription: String? { message }

    init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }
}

struct ControlResponse: Codable, Sendable {
    var targets: [ControlWindow]?
    var recording: ControlRecording?
    var export: ControlExport?
    var error: ControlFailure?
}
