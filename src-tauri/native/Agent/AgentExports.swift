import AVFoundation

@MainActor
final class AgentExports {
    private let exports: ExportService
    private let library: RecordingLibrary
    private var history: ExportHistory { exports.history }

    init(exports: ExportService = .shared, library: RecordingLibrary = .shared) {
        self.exports = exports
        self.library = library
    }

    func start(_ id: UUID, options: ControlExportOptions, recordings: RecordingService) throws -> ControlExport {
        if let entry = history.entries.first(where: { $0.id == id }) {
            guard entry.automation == options else {
                throw ControlFailure("REQUEST_CONFLICT", "That job ID belongs to a different export request.")
            }
            return try status(id)
        }
        guard options.startMS >= 0, options.endMS.map({ $0 > options.startMS }) ?? true else {
            throw ControlFailure("INVALID_RANGE", "The end time must follow a nonnegative start time.")
        }
        guard !exports.hasActiveAutomation else { throw ControlFailure("BUSY", "An agent export is already running.") }
        guard let recording = recordings.recovery.records.values.first(where: {
            $0.automation != nil && $0.assetID == options.assetID
        }), let published = recording.output,
              let source = try? library.sourceURL(options.assetID),
              (try? RecoveryFileStamp(source)) == published.stamp else {
            throw ControlFailure("ASSET_UNAVAILABLE", "The recording asset is unavailable or has changed.")
        }
        let format: VideoExport = options.format == .mp4 ? .mp4 : .gif
        let directory = recordings.recordingsDirectory.appending(path: "Exports", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let file = directory.appending(path: "Kap2-\(id.uuidString).\(format.fileExtension)")
        let job = ExportService.Job(id: id, source: source, destination: file, format: format,
                                    collisions: .fail, automation: options)
        exports.start(job, describeFailure: Self.failureDetails) { job, progress in
            let range = try await Self.range(for: job.source, options: options)
            let published = try await job.write(source: job.source, range: range, reporting: progress)
            return ExportService.Output(file: published)
        }
        return try status(id)
    }

    func status(_ id: UUID) throws -> ControlExport {
        guard let entry = history.entries.first(where: { $0.id == id }), let options = entry.automation else {
            throw ControlFailure("EXPORT_NOT_FOUND", "There is no agent export with this ID.")
        }
        let completed = entry.status == .completed
        if completed, !FileManager.default.isReadableFile(atPath: entry.output.path) {
            throw ControlFailure("ASSET_UNAVAILABLE", "The exported file is no longer at its original path.")
        }
        return ControlExport(jobID: id, assetID: options.assetID, state: entry.status.rawValue, format: options.format,
                             path: completed ? entry.output.path : nil,
                             issue: entry.status == .exporting ? nil : entry.detail, errorCode: entry.errorCode)
    }

    func cancel(_ id: UUID) {
        if history.entries.contains(where: { $0.id == id && $0.automation != nil }) {
            exports.cancel(id)
        }
    }

    private static func failureDetails(_ error: any Error, canceled: Bool) -> ExportService.FailureDetails? {
        if let error = error as? ControlFailure {
            return .init(message: error.message, code: error.code)
        }
        if let error = error as? POSIXError, error.code == .EEXIST {
            return .init(message: "A file already exists at the export destination.", code: "DESTINATION_EXISTS")
        }
        return canceled ? nil : .init(message: error.localizedDescription, code: "EXPORT_FAILED")
    }

    private nonisolated static func range(for source: URL, options: ControlExportOptions) async throws -> CMTimeRange {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration)
        let start = CMTime(value: Int64(options.startMS), timescale: 1000)
        let end = options.endMS.map { CMTime(value: Int64($0), timescale: 1000) } ?? duration
        guard duration.isNumeric, start < end, end <= duration else {
            throw ControlFailure("INVALID_RANGE", "The selected time range is outside the recording.")
        }
        return CMTimeRange(start: start, end: end)
    }
}
