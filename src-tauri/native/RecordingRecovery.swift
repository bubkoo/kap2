import AppKit
import AVFoundation
import Darwin

// A timeout reports delay; it never supplies a missing terminal callback.
struct CaptureCompletion {
    var streamStopped = false
    var outputPending = false
    private(set) var claimed = false

    mutating func claim() -> Bool {
        guard streamStopped, !outputPending, !claimed else { return false }
        claimed = true
        return true
    }
}

struct RecoveryFileStamp: Codable, Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let seconds: Int64
    let nanoseconds: Int64

    init(_ url: URL) throws {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard value.st_mode & S_IFMT == S_IFREG, value.st_size > 0 else { throw RecoveryError.unavailable }
        device = value.st_dev
        inode = value.st_ino
        size = value.st_size
        seconds = Int64(value.st_mtimespec.tv_sec)
        nanoseconds = Int64(value.st_mtimespec.tv_nsec)
    }
}

struct AutomationRecording: Codable, Equatable, Sendable {
    let targetID: UUID
    let durationSeconds: Int
}

struct RecoveryRecording: Codable, Identifiable, Sendable {
    enum Phase: String, Codable { case starting, recording, pausing, paused, resuming, stopping, saving, interrupted, failed, saved }
    struct Part: Codable, Sendable {
        let name: String
        var finished = false
        var fragmented: Bool?
        var completedName: String { "completed-\(name)" }
        var isRecoveryCandidate: Bool { finished || fragmented == true }

        func readableURL(in folder: URL) -> URL {
            let completed = folder.appending(path: completedName)
            if (try? RecoveryFileStamp(completed)) != nil { return completed }
            return folder.appending(path: name)
        }
    }
    struct Attempt: Codable, Sendable {
        let id: UUID
        let destination: URL
        let staging: URL
        var stamp: RecoveryFileStamp?
        var included: [String] = []
    }
    struct Output: Codable, Sendable { let url: URL; let stamp: RecoveryFileStamp }

    var version = 1
    let id: UUID
    let createdAt: Date
    var destination: URL
    var phase = Phase.starting
    var parts: [Part] = []
    var issue: String?
    var attempt: Attempt?
    var output: Output?
    var addedToHistory: Bool?
    var pluginStates: [String: Data]?
    var captureFrameRate: Int?
    var automation: AutomationRecording?
    var automationFailureCode: String?
    var assetID: UUID?

    var completedCount: Int { parts.filter(\.finished).count }
    var unfinishedCount: Int { parts.count - completedCount }
    var hasRecoveryCandidates: Bool { parts.contains(where: \.isRecoveryCandidate) }
    var needsAttention: Bool { phase != .saved || unfinishedCount > 0 || issue != nil }
}

enum RecoveryError: LocalizedError {
    case unavailable, noCompletedParts, busy, inUse, changedSource, outputExists, pluginCleanupPending
    var errorDescription: String? {
        switch self {
        case .unavailable: "A segment is missing, empty or unreadable. Its files have been kept."
        case .noCompletedParts: "No playable recording data could be recovered. The source files are still available."
        case .busy: "Wait for the current recording or save to finish before recovering."
        case .inUse: "This recording is in use by another Kap2 process."
        case .changedSource: "A source segment changed during recovery. No video was published; please try again after recording has stopped."
        case .outputExists: "A file already exists at this location. Choose Save As… to preserve it."
        case .pluginCleanupPending: "A recording plugin still needs cleanup."
        }
    }
}

private final class RecoveryLease {
    private var descriptor: Int32

    init(folder: URL) throws {
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw RecoveryError.unavailable }
        let path = folder.appending(path: ".lock").path
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            close(descriptor)
            if code == EWOULDBLOCK { throw RecoveryError.inUse }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        self.descriptor = descriptor
    }

    func release() {
        if descriptor >= 0 { close(descriptor); descriptor = -1 }
    }

    deinit { release() }
}

@MainActor
final class RecordingRecovery {
    enum PartFormat: String, CaseIterable { case mp4, mov }
    static let changed = Notification.Name("Kap2RecoveryChanged")
    static let directory = URL.moviesDirectory.appending(path: "Kap2/.recovery", directoryHint: .isDirectory)
    typealias Writer = @Sendable ([URL], URL, @escaping @Sendable (Double) async -> Void) async throws -> Void

    let directory: URL
    private(set) var records: [UUID: RecoveryRecording] = [:]
    private(set) var loadIssues: [String] = []
    private(set) var stalled = Set<UUID>()
    private(set) var cancelRequested = Set<UUID>()
    private(set) var progress: [UUID: Double] = [:]
    private(set) var activeCaptureID: UUID?
    private var captureLease: RecoveryLease?
    var onAttention: (() -> Void)?
    var onActivity: (() -> Void)?
    var onSettled: ((UUID, Result<URL, any Error>) -> Void)?
    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var lastAdvance: [UUID: ContinuousClock.Instant] = [:]
    private let stallAfter: Duration
    private let writer: Writer?

    var isSaving: Bool { !jobs.isEmpty }
    var pending: [RecoveryRecording] { records.values.filter(\.needsAttention).sorted { $0.createdAt > $1.createdAt } }
    var hasInterruptedRecordings: Bool { records.values.contains { $0.output == nil } }
    var hasRecoverableRecordings: Bool { records.values.contains(where: canRecover) }
    var pendingHistory: [RecoveryRecording] { records.values.filter { $0.output != nil && $0.addedToHistory != true } }
    var pendingPluginCleanup: [RecoveryRecording] { records.values.filter { $0.pluginStates?.isEmpty == false } }
    func isSaving(_ id: UUID) -> Bool { jobs[id] != nil }
    func folder(_ id: UUID) -> URL { directory.appending(path: id.uuidString, directoryHint: .isDirectory) }

    func canRecover(_ record: RecoveryRecording) -> Bool {
        guard activeCaptureID == nil, !isSaving, record.output == nil else { return false }
        let folder = folder(record.id)
        return record.parts.contains { part in
            guard part.isRecoveryCandidate else { return false }
            let url = part.readableURL(in: folder)
            return FileManager.default.isReadableFile(atPath: url.path) && (try? RecoveryFileStamp(url)) != nil
        }
    }

    init(directory: URL = RecordingRecovery.directory, stallAfter: Duration = .seconds(30),
         writer: Writer? = nil) {
        self.directory = directory
        self.stallAfter = stallAfter
        self.writer = writer
        load()
    }

    @discardableResult
    func create(id: UUID = UUID(), destination: URL, capturing: Bool = false,
                automation: AutomationRecording? = nil) throws -> RecoveryRecording {
        guard activeCaptureID == nil, !isSaving else { throw RecoveryError.busy }
        guard records[id] == nil else { throw RecoveryError.unavailable }
        var record = RecoveryRecording(id: id, createdAt: .now, destination: destination)
        record.automation = automation
        try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lease = try RecoveryLease(folder: folder(id))
        try persist(record)
        records[id] = record
        if capturing {
            activeCaptureID = id
            captureLease = lease
        }
        notify()
        return record
    }

    func endCapture(_ id: UUID) {
        guard activeCaptureID == id else { return }
        captureLease = nil
        activeCaptureID = nil
        notify()
    }

    func discardCapture(_ id: UUID) throws {
        guard activeCaptureID == id, let record = records[id], record.phase == .stopping, record.output == nil else {
            throw RecoveryError.unavailable
        }
        guard record.pluginStates?.isEmpty != false else { throw RecoveryError.pluginCleanupPending }
        try FileManager.default.trashItem(at: folder(id), resultingItemURL: nil)
        records[id] = nil
        endCapture(id)
    }

    func beginPart(_ id: UUID, format: PartFormat = .mp4, fragmented: Bool = false) throws -> URL {
        guard let record = records[id], record.output == nil else { throw RecoveryError.unavailable }
        let name = "part-\(record.parts.count + 1).\(format.rawValue)"
        try update(id) { $0.parts.append(.init(name: name, fragmented: fragmented ? true : nil)) }
        return folder(id).appending(path: name)
    }

    func finishPart(_ id: UUID, url: URL) throws {
        guard let part = records[id]?.parts.first(where: { $0.name == url.lastPathComponent }) else {
            throw RecoveryError.unavailable
        }
        let completed = folder(id).appending(path: part.completedName)
        // After the writer's terminal callback, the name itself also records completion.
        // A process exit between this rename and the journal write cannot hide this part.
        _ = renamex_np(url.path, completed.path, UInt32(RENAME_EXCL))
        try update(id) { record in
            if let index = record.parts.firstIndex(where: { $0.name == part.name }) {
                record.parts[index].finished = true
            }
        }
    }

    func setPhase(_ id: UUID, _ phase: RecoveryRecording.Phase, issue: String? = nil) throws {
        try update(id) { $0.phase = phase; $0.issue = issue }
    }

    func setPluginState(_ id: UUID, service: String, data: Data?) throws {
        try update(id) {
            var states = $0.pluginStates ?? [:]
            states[service] = data
            $0.pluginStates = states.isEmpty ? nil : states
        }
    }

    func setCaptureDestination(_ url: URL, for id: UUID) throws {
        guard activeCaptureID == id, let record = records[id],
              record.parts.isEmpty || record.phase == .stopping else { return }
        try update(id) { $0.destination = url }
    }

    func setCaptureFrameRate(_ frameRate: Int, for id: UUID) throws {
        guard activeCaptureID == id, records[id]?.parts.isEmpty == true else { return }
        try update(id) { $0.captureFrameRate = frameRate }
    }

    func report(_ id: UUID, _ message: String, automationCode: String? = nil) {
        do {
            try update(id) {
                $0.phase = .failed
                $0.issue = message
                $0.automationFailureCode = automationCode
            }
        }
        catch { loadIssues.append("Could not update the recovery log. \(error.localizedDescription)"); notify() }
    }

    func acknowledgeHistory(_ id: UUID, assetID: UUID? = nil) throws {
        guard records[id]?.output != nil, records[id]?.addedToHistory != true else { return }
        let lease = try RecoveryLease(folder: folder(id))
        defer { lease.release() }
        try update(id) {
            $0.assetID = assetID
            $0.addedToHistory = true
        }
    }

    @discardableResult
    func save(_ id: UUID, to destination: URL? = nil) throws -> Task<Void, Never> {
        guard activeCaptureID == nil, jobs.isEmpty else { throw RecoveryError.busy }
        guard records[id] != nil else { throw RecoveryError.unavailable }
        let lease = try RecoveryLease(folder: folder(id))
        let record = try reconcile(read(from: folder(id)))
        if let output = record.output {
            guard (try? RecoveryFileStamp(output.url)) == output.stamp else { throw RecoveryError.unavailable }
            lease.release()
            onSettled?(id, .success(output.url))
            return Task {}
        }
        let target = destination ?? record.attempt?.destination ?? record.destination
        guard target.isFileURL, target.pathExtension.lowercased() == "mp4" else { throw RecoveryError.unavailable }
        let attemptID = UUID()
        let stagingFolder = target.deletingLastPathComponent().appending(path: ".Kap2-save-\(attemptID)", directoryHint: .isDirectory)
        let staging = stagingFolder.appending(path: "recording.mp4")
        let attempt = RecoveryRecording.Attempt(id: attemptID, destination: target, staging: staging)
        try update(id) { $0.phase = .saving; $0.issue = nil; $0.attempt = attempt }
        lastAdvance[id] = .now
        let task = Task {
            var result: Result<URL, any Error> = .failure(RecoveryError.unavailable)
            let monitor = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: min(stallAfter, .seconds(1)))
                    guard !Task.isCancelled else { return }
                    if let last = lastAdvance[id], last.duration(to: .now) >= stallAfter,
                       stalled.insert(id).inserted {
                        notify()
                        onAttention?()
                    }
                }
            }
            var ownsStaging = false
            defer {
                monitor.cancel()
                if ownsStaging { try? FileManager.default.removeItem(at: stagingFolder) }
                lease.release()
                jobs[id] = nil
                progress[id] = nil
                lastAdvance[id] = nil
                stalled.remove(id)
                cancelRequested.remove(id)
                notify()
                onSettled?(id, result)
            }
            do {
                if FileManager.default.fileExists(atPath: target.path) { throw RecoveryError.outputExists }
                let snapshot = try await Self.inspect(record, in: folder(id))
                try Task.checkCancellation()
                try update(id) { $0.issue = snapshot.notes.isEmpty ? nil : snapshot.notes.joined(separator: "\n") }
                try FileManager.default.createDirectory(at: stagingFolder, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                ownsStaging = true
                let reportProgress: @Sendable (Double) async -> Void = { value in
                    await self.advance(id, attempt: attemptID, value: value)
                }
                if let writer {
                    try await writer(snapshot.urls, staging, reportProgress)
                } else {
                    try await Self.write(snapshot.urls, staging, reportProgress, frameRate: record.captureFrameRate,
                                         includesFragments: snapshot.includesFragments)
                }
                try Task.checkCancellation()
                for (url, stamp) in zip(snapshot.urls, snapshot.stamps) {
                    guard try RecoveryFileStamp(url) == stamp else { throw RecoveryError.changedSource }
                }
                let stamp = try RecoveryFileStamp(staging)
                // Persist the inode before the exclusive rename. Restart can prove publication
                // even if the process dies before the following completed-state write.
                try update(id) {
                    $0.attempt?.stamp = stamp
                    $0.attempt?.included = snapshot.names
                }
                guard records[id]?.attempt?.id == attemptID else { throw CancellationError() }
                try Task.checkCancellation()
                guard renamex_np(staging.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
                    if errno == EEXIST { throw RecoveryError.outputExists }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                do { try complete(id, url: target, stamp: stamp, included: snapshot.names) }
                catch {
                    // Publication already succeeded. Keep the originals and let startup reconcile
                    // the durable pre-publication stamp instead of exporting a second copy.
                    loadIssues.append("Video saved, but the recovery log could not be updated. Original segments are kept. \(error.localizedDescription)")
                    onAttention?()
                }
                result = .success(target)
            } catch {
                // Sources stay in the recovery folder. This attempt's staging folder
                // can be removed only after the worker has returned.
                let message = error is CancellationError || Task.isCancelled
                    ? "Save canceled. Original segments are kept. You can retry when ready."
                    : "Save failed. Original segments are kept. \(error.localizedDescription)"
                report(id, message)
                result = .failure(error)
            }
        }
        jobs[id] = task
        notify()
        return task
    }

    func cancel(_ id: UUID) {
        guard let job = jobs[id] else { return }
        cancelRequested.insert(id)
        job.cancel()
        notify()
    }

    private func advance(_ id: UUID, attempt: UUID, value: Double) {
        guard records[id]?.attempt?.id == attempt, !cancelRequested.contains(id), value.isFinite,
              value <= 1, value > (progress[id] ?? 0) + 0.002 else { return }
        progress[id] = value
        lastAdvance[id] = .now
        stalled.remove(id)
        notify()
    }

    private func update(_ id: UUID, edit: (inout RecoveryRecording) -> Void) throws {
        guard var record = records[id] else { throw RecoveryError.unavailable }
        edit(&record)
        records[id] = record
        defer { notify() }
        try persist(record)
    }

    private func persist(_ record: RecoveryRecording) throws {
        let data = try JSONEncoder().encode(record)
        try data.write(to: folder(record.id).appending(path: "session.json"), options: .atomic)
    }

    private func complete(_ id: UUID, url: URL, stamp: RecoveryFileStamp, included: [String]) throws {
        try update(id) { $0.phase = .saved; $0.output = .init(url: url, stamp: stamp); $0.attempt = nil }
        // Only clean known finalized inputs after durable publication. Unfinished tails remain.
        let parts = records[id]?.parts ?? []
        for part in parts where part.finished && included.contains(part.name) {
            try? FileManager.default.removeItem(at: part.readableURL(in: folder(id)))
        }
    }

    private func read(from folder: URL) throws -> RecoveryRecording {
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw RecoveryError.unavailable }
        let record = try JSONDecoder().decode(RecoveryRecording.self, from: Data(contentsOf: folder.appending(path: "session.json")))
        guard record.version == 1, folder.lastPathComponent == record.id.uuidString,
              record.parts.enumerated().allSatisfy({ index, part in
                  PartFormat.allCases.contains { part.name == "part-\(index + 1).\($0.rawValue)" }
              }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return record
    }

    private func reconcile(_ original: RecoveryRecording) throws -> RecoveryRecording {
        var record = original
        for index in record.parts.indices where !record.parts[index].finished {
            let url = folder(record.id).appending(path: record.parts[index].completedName)
            if (try? RecoveryFileStamp(url)) != nil { record.parts[index].finished = true }
        }
        records[record.id] = record
        if let attempt = record.attempt, let stamp = attempt.stamp,
           (try? RecoveryFileStamp(attempt.destination)) == stamp {
            try complete(record.id, url: attempt.destination, stamp: stamp, included: attempt.included)
        } else if record.parts.map(\.finished) != original.parts.map(\.finished) {
            try persist(record)
        }
        return records[record.id] ?? record
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        do {
            for folder in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                do {
                    // Another running process owns its capture or save until it settles.
                    let lease = try RecoveryLease(folder: folder)
                    defer { lease.release() }
                    let record = try reconcile(read(from: folder))
                    if record.phase != .saved && record.phase != .failed && record.phase != .interrupted {
                        try setPhase(record.id, .interrupted,
                                     issue: record.hasRecoveryCandidates
                                         ? "Recording was interrupted. Recover the playable segments below."
                                         : "No recoverable segments were found. The source files are still available.")
                    }
                } catch RecoveryError.inUse {
                    continue
                } catch {
                    loadIssues.append("Could not read \(folder.lastPathComponent). Its recovery files have been preserved. \(error.localizedDescription)")
                }
            }
        } catch { loadIssues.append("Could not load recording recovery. \(error.localizedDescription)") }
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changed, object: self)
        onActivity?()
    }

    private struct Snapshot: Sendable {
        var urls: [URL] = []
        var names: [String] = []
        var stamps: [RecoveryFileStamp] = []
        var notes: [String] = []
        var includesFragments = false
    }

    private nonisolated static func inspect(_ record: RecoveryRecording, in folder: URL) async throws -> Snapshot {
        var result = Snapshot()
        for part in record.parts {
            try Task.checkCancellation()
            guard part.isRecoveryCandidate else {
                result.notes.append("\(part.name) was kept separately because recording was interrupted.")
                continue
            }
            let url = part.readableURL(in: folder)
            do {
                let stamp = try RecoveryFileStamp(url)
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: !part.finished])
                let duration = try await asset.load(.duration)
                guard duration.isNumeric, duration > .zero, try await asset.load(.isPlayable),
                      let video = try await asset.loadTracks(withMediaType: .video).first else {
                    throw RecoveryError.unavailable
                }
                let range = try await video.load(.timeRange)
                guard range.isValid, range.duration > .zero else { throw RecoveryError.unavailable }
                let generator = AVAssetImageGenerator(asset: asset)
                generator.maximumSize = CGSize(width: 32, height: 32)
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                _ = try await generator.image(at: range.start)
                let fromEnd = min(CMTime(value: 1, timescale: 60), CMTimeMultiplyByFloat64(range.duration, multiplier: 0.5))
                _ = try await generator.image(at: range.end - fromEnd)
                guard try RecoveryFileStamp(url) == stamp else { throw RecoveryError.changedSource }
                result.urls.append(url)
                result.names.append(part.name)
                result.stamps.append(stamp)
                if !part.finished {
                    result.includesFragments = true
                    result.notes.append("Recovered playable fragments from \(part.name). The source file was kept.")
                }
            } catch is CancellationError { throw CancellationError() }
            catch { result.notes.append("\(part.name) could not be read and was kept unchanged.") }
        }
        guard !result.urls.isEmpty else { throw RecoveryError.noCompletedParts }
        return result
    }

    nonisolated static func write(_ sources: [URL], _ destination: URL,
                                  _ progress: @escaping @Sendable (Double) async -> Void,
                                  frameRate: Int? = nil, includesFragments: Bool = false) async throws {
        if sources.count == 1, try await canReuseSegment(sources[0], frameRate: includesFragments ? nil : frameRate) {
            if includesFragments {
                // Remux the readable prefix with its timestamps and separate audio tracks.
                let asset = AVURLAsset(url: sources[0], options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
                    throw RecoveryError.unavailable
                }
                export.shouldOptimizeForNetworkUse = true
                let states = export.states(updateInterval: 1)
                let monitor = Task {
                    for await state in states {
                        if case let .exporting(value) = state { await progress(value.fractionCompleted) }
                    }
                }
                defer { monitor.cancel() }
                try await export.export(to: destination, as: .mp4)
            } else {
                try await Task.detached(priority: .utility) {
                    try Task.checkCancellation()
                    if link(sources[0].path, destination.path) != 0 {
                        try FileManager.default.copyItem(at: sources[0], to: destination)
                    }
                }.value
            }
        } else {
            try await RecordingJoin.write(sources, to: destination, preferredFrameRate: frameRate, progress: progress)
        }
    }

    private nonisolated static func canReuseSegment(_ url: URL, frameRate: Int?) async throws -> Bool {
        guard let frameRate, frameRate > 30 else { return true }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return false }
        let actual = try await track.load(.nominalFrameRate)
        return abs(actual - Float(frameRate)) < 0.25
    }
}
