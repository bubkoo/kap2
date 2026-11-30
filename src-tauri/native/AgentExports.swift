import AVFoundation

@MainActor
final class AgentExports {
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let history = ExportHistory.shared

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
        guard tasks.isEmpty else { throw ControlFailure("BUSY", "An agent export is already running.") }
        guard let recording = recordings.recovery.records.values.first(where: {
            $0.automation != nil && $0.assetID == options.assetID
        }), let published = recording.output,
              let source = try? RecordingLibrary.shared.sourceURL(options.assetID),
              (try? RecoveryFileStamp(source)) == published.stamp else {
            throw ControlFailure("ASSET_UNAVAILABLE", "The recording asset is unavailable or has changed.")
        }
        let format: VideoExport = options.format == .mp4 ? .mp4 : .gif
        let directory = recordings.recordingsDirectory.appending(path: "Exports", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let file = directory.appending(path: "Kap2-\(id.uuidString).\(format.fileExtension)")
        history.begin(id, source: source, output: file, format: format, automation: options,
                      cancel: { [weak self] in self?.cancel(id) })
        tasks[id] = Task {
            defer { tasks[id] = nil }
            do {
                let range = try await Self.range(for: source, options: options)
                try await format.write(source: source, destination: file, range: range, replaceExisting: false)
                history.finish(id, status: .completed)
            } catch is CancellationError {
                history.finish(id, status: .canceled)
            } catch let error as ControlFailure {
                history.finish(id, status: .failed, detail: error.message, errorCode: error.code)
            } catch let error as POSIXError where error.code == .EEXIST {
                history.finish(id, status: .failed, detail: "A file already exists at the export destination.",
                               errorCode: "DESTINATION_EXISTS")
            } catch {
                let canceled = Task.isCancelled
                history.finish(id, status: canceled ? .canceled : .failed,
                               detail: canceled ? nil : error.localizedDescription,
                               errorCode: canceled ? nil : "EXPORT_FAILED")
            }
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
                             path: completed ? entry.output.path : nil, issue: entry.detail, errorCode: entry.errorCode)
    }

    func cancel(_ id: UUID) { tasks[id]?.cancel() }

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
