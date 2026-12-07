import Foundation

@MainActor
final class ExportHistory {
    static let shared = ExportHistory()
    static let changed = Notification.Name("Kap2ExportHistoryChanged")

    enum Status: String, Codable, Sendable {
        case exporting, completed, canceled, failed, interrupted

        var title: String {
            switch self {
            case .exporting: L10n.text("export.status.exporting")
            case .completed: L10n.text("export.status.completed")
            case .canceled: L10n.text("export.status.canceled")
            case .failed: L10n.text("export.status.failed")
            case .interrupted: L10n.text("export.status.interrupted")
            }
        }

    }

    struct Entry: Codable, Identifiable {
        let id: UUID
        let source: URL
        var output: URL
        let format: VideoExport
        let date: Date
        var status = Status.exporting
        var detail: String?
        var localizedDetail: L10n.Message?
        var automation: ControlExportOptions?
        var errorCode: String?

        var displayDetail: String? { localizedDetail?.localized ?? detail }
        var fileKey: FileKey { FileKey(id: id, output: output, status: status) }
    }

    struct FileKey: Hashable, Sendable {
        let id: UUID
        let output: URL
        let status: Status

        func check() -> Bool? {
            if status == .exporting { return false }
            var isDirectory: ObjCBool = false
            let files = FileManager.default
            guard files.fileExists(atPath: output.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
            return status == .completed && files.isReadableFile(atPath: output.path)
        }
    }

    private struct Actions {
        let cancel: () -> Void
        let retry: (() -> Void)?
    }

    private let file: URL
    private var actions: [UUID: Actions] = [:]
    private(set) var entries: [Entry] = []
    private(set) var issue: String?
    private var canPersist = true
    private var historyAvailable: Bool?

    var hasVisibleEntries: Bool { historyAvailable ?? !entries.isEmpty }

    func refreshHistoryAvailability() async -> Bool {
        let snapshot = entries.map(\.fileKey)
        let available = await Task.detached(priority: .userInitiated) {
            snapshot.contains { $0.check() != nil }
        }.value
        if snapshot == entries.map(\.fileKey) { historyAvailable = available }
        return hasVisibleEntries
    }

    func checkFiles(_ keys: [FileKey]) async -> [FileKey: Bool] {
        let worker = Task.detached(priority: .userInitiated) {
            var result: [FileKey: Bool] = [:]
            for key in keys {
                if Task.isCancelled { break }
                result[key] = key.check()
            }
            return result
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        if !Task.isCancelled, keys == entries.map(\.fileKey) { historyAvailable = !result.isEmpty }
        return result
    }

    init(file: URL = URL.applicationSupportDirectory.appending(path: "Kap2/exports.json")) {
        self.file = file
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))
                for index in entries.indices where entries[index].status == .exporting {
                    entries[index].status = .interrupted
                    let detail = L10n.Message("history.export.interruptedHelp")
                    entries[index].detail = detail.english
                    entries[index].localizedDetail = detail
                }
            } catch {
                canPersist = false
                issue = L10n.text("history.export.readError", ["detail": L10n.describe(error)])
            }
        }
    }

    func begin(_ id: UUID, source: URL, output: URL, format: VideoExport,
               automation: ControlExportOptions? = nil, cancel: @escaping () -> Void, retry: (() -> Void)? = nil) {
        entries.insert(Entry(id: id, source: source, output: output, format: format, date: .now,
                             automation: automation), at: 0)
        actions[id] = Actions(cancel: cancel, retry: retry)
        persist()
    }

    func finish(_ id: UUID, status: Status, detail: String? = nil, errorCode: String? = nil,
                localizedDetail: L10n.Message? = nil, output: URL? = nil) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].status = status
        entries[index].detail = localizedDetail?.english ?? detail
        entries[index].localizedDetail = localizedDetail
        entries[index].errorCode = errorCode
        if let output { entries[index].output = output }
        if status == .completed || actions[id]?.retry == nil { actions[id] = nil }
        persist()
    }

    func progress(_ id: UUID, detail: String) {
        guard let index = entries.firstIndex(where: { $0.id == id && $0.status == .exporting }) else { return }
        entries[index].detail = detail
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    func canRetry(_ id: UUID) -> Bool { actions[id]?.retry != nil }
    func cancel(_ id: UUID) { actions[id]?.cancel() }
    func retry(_ id: UUID) { actions[id]?.retry?() }

    private func persist() {
        historyAvailable = nil
        defer { NotificationCenter.default.post(name: Self.changed, object: self) }
        guard canPersist else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: file, options: .atomic)
            issue = nil
        } catch { issue = L10n.text("history.export.saveError", ["detail": L10n.describe(error)]) }
    }
}
