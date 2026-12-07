import AVFoundation

@MainActor
final class ExportService {
    static let shared = ExportService(history: .shared)

    struct EncodingSettings {
        var gifSettings = GIFSettings()
        var muteAudio = false
        var size: ExportSize?
        var fps: Int?
        var loops: Bool?
    }

    struct Job {
        let id: UUID
        let source: URL
        let destination: URL
        let format: VideoExport
        var collisions: VideoExport.CollisionPolicy = .replace
        var automation: ControlExportOptions?
        var settings = EncodingSettings()

        @MainActor
        func write(source: URL, range: CMTimeRange, preparedGIF: VideoExport.PreparedGIF? = nil,
                   reporting progress: @escaping Progress) async throws -> URL {
            let exporting = L10n.text("export.result.exporting", ["format": format.title])
            progress(exporting, nil)
            return try await format.write(source: source, destination: destination, range: range,
                gifSettings: settings.gifSettings, muteAudio: settings.muteAudio, size: settings.size,
                fps: settings.fps, loops: settings.loops, collisions: collisions, preparedGIF: preparedGIF) { update in
                    switch update {
                    case .encoding(let fraction): progress(exporting, min(fraction, 0.99))
                    case .finishing: progress(L10n.text("export.result.saving"), nil)
                    }
                }
        }
    }

    struct Output {
        let file: URL
        var detail: L10n.Message?
    }

    enum Outcome {
        case completed(Output)
        case canceled
        case failed(any Error)
    }

    struct FailureDetails {
        var message: String?
        var localizedMessage: L10n.Message?
        var code: String?
    }

    typealias Progress = @MainActor @Sendable (String, Double?) -> Void

    private struct ActiveJob {
        let task: Task<Void, Never>
        let isAutomation: Bool
    }

    let history: ExportHistory
    private var active: [UUID: ActiveJob] = [:]

    init(history: ExportHistory) { self.history = history }

    var hasActiveAutomation: Bool { active.values.contains(where: \.isAutomation) }

    func cancel(_ id: UUID) { active[id]?.task.cancel() }

    @discardableResult
    func start(_ job: Job, retry: (() -> Void)? = nil, onProgress: Progress? = nil,
               onFinish: ((Outcome) -> Void)? = nil,
               describeFailure: @escaping (any Error, Bool) -> FailureDetails? = { error, canceled in
                   canceled ? nil : FailureDetails(localizedMessage: .init("common.verbatim", error: error))
               },
               run: @escaping @MainActor (Job, @escaping Progress) async throws -> Output) -> Task<Void, Never> {
        let id = job.id
        let progress: Progress = { [weak self] message, fraction in
            guard let self, active[id]?.task.isCancelled == false else { return }
            let fraction = fraction.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
            let detail = fraction.map { message + " · " + $0.formatted(.percent.precision(.fractionLength(0))) } ?? message
            history.progress(id, detail: detail)
            onProgress?(detail, fraction)
        }
        let task = Task {
            let outcome: Outcome
            do {
                try Task.checkCancellation()
                let output = try await run(job, progress)
                history.finish(id, status: .completed, localizedDetail: output.detail, output: output.file)
                outcome = .completed(output)
            } catch {
                let failure = error is CancellationError ? nil : describeFailure(error, Task.isCancelled)
                if let failure {
                    history.finish(id, status: .failed, detail: failure.message, errorCode: failure.code,
                                   localizedDetail: failure.localizedMessage)
                    outcome = .failed(error)
                } else {
                    history.finish(id, status: .canceled)
                    outcome = .canceled
                }
            }
            active[id] = nil
            onFinish?(outcome)
        }
        active[id] = ActiveJob(task: task, isAutomation: job.automation != nil)
        history.begin(id, source: job.source, output: job.destination, format: job.format,
                      automation: job.automation, cancel: { [weak self] in self?.cancel(id) }, retry: retry)
        return task
    }

    static func complete(writing write: () async throws -> URL,
                         delivering deliver: ((URL) async throws -> L10n.Message?)?) async throws -> Output {
        let file = try await write()
        // Disk publication completes the job. External delivery is a separate cancellable step.
        guard let deliver else { return Output(file: file) }
        try Task.checkCancellation()
        let detail = try await deliver(file)
        try Task.checkCancellation()
        return Output(file: file, detail: detail)
    }
}
