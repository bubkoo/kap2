import Foundation
import UniformTypeIdentifiers

enum VideoInput {
    static let extensions = ["mp4", "mov", "m4v"]
    static var contentTypes: [UTType] { extensions.compactMap { UTType(filenameExtension: $0) } }
    static func supports(_ url: URL) -> Bool { url.isFileURL && extensions.contains(url.pathExtension.lowercased()) }
}

struct EditSettings: Codable, Equatable, Sendable {
    var start = 0.0
    var end: Double?
    var crop: CGRect?
    var format = "mp4"
    var gifSide = 720
    var gifFPS = 12
    var muteAudio: Bool?
    var exportScale: Double?
    var exportFPS: Int?
    var exportDestination: String?
    var editPlugin: String?
    var exportLoops: Bool?
}

struct RecordingEntry: Codable, Identifiable, Sendable {
    struct Fingerprint: Codable, Equatable, Sendable {
        let size: Int
        let modified: Date

        init(_ url: URL) throws {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            guard values.isRegularFile == true, FileManager.default.isReadableFile(atPath: url.path) else {
                throw LibraryError.unreadable
            }
            size = values.fileSize ?? 0
            modified = values.contentModificationDate ?? .distantPast
        }
    }

    let id: UUID
    var path: String
    var bookmark: Data?
    let addedAt: Date
    let recordedAt: Date
    var fingerprint: Fingerprint
    var duration: Double?
    var videoSize: CGSize?
    var frameRate: Int?
    var edits: EditSettings?
    // Preserve preset IDs written by older versions of the recording library.
    var backdropPresetID: String?
}

enum LibraryError: Kap2DisplayError {
    case unreadable, unsupported

    var localizationKey: String {
        switch self {
        case .unreadable: "history.error.unreadable"
        case .unsupported: "history.error.format"
        }
    }
}

@MainActor
final class RecordingLibrary {
    static let shared = RecordingLibrary()
    static let changed = Notification.Name("Kap2RecordingLibraryChanged")
    static let issue = Notification.Name("Kap2RecordingLibraryIssue")
    nonisolated static let recordingsDirectory = URL.moviesDirectory.appending(path: "Kap2", directoryHint: .isDirectory)

    private struct Document: Codable {
        var version = 1
        var entries: [RecordingEntry]
    }

    private let file: URL
    private var entries: [RecordingEntry] = []
    private var sourceRevision = 0
    private var historyAvailable: Bool?
    private var saveTask: Task<Void, Never>?
    private var loadError: Error?
    private(set) var lastError: String?

    var recordings: [RecordingEntry] { entries.sorted { $0.addedAt > $1.addedAt } }

    var hasVisibleEntries: Bool { historyAvailable ?? !entries.isEmpty }

    init(file: URL = URL.applicationSupportDirectory.appending(path: "Kap2/history.json")) {
        self.file = file
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: file))
                guard document.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
                entries = document.entries
            }
        } catch {
            loadError = error
            lastError = L10n.text("history.recording.readError", ["detail": L10n.describe(error)])
        }
    }

    struct HistoryItem: Sendable {
        let entry: RecordingEntry
        let url: URL
    }

    private struct HistoryFile: Sendable {
        let url: URL
        let fingerprint: RecordingEntry.Fingerprint
        let movedBookmark: Data?
    }

    private struct HistoryScan: Sendable {
        var matches: [UUID: HistoryFile] = [:]
        var newEntries: [RecordingEntry] = []
        var directoryError: (any Error)?
    }

    func refreshHistory() async -> [HistoryItem]? {
        while !Task.isCancelled {
            let snapshot = entries
            let revision = sourceRevision
            let worker = Task.detached(priority: .userInitiated) { Self.scanHistory(snapshot) }
            let scan = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return nil }
            // An import, recording, or file move can change the catalog while the scan is running.
            guard revision == sourceRevision else { continue }
            return applyHistory(scan)
        }
        return nil
    }

    func refreshHistoryAvailability() async -> Bool {
        let snapshot = entries
        let revision = sourceRevision
        let available = await Task.detached(priority: .userInitiated) {
            if snapshot.reversed().contains(where: { Self.isHistoryFile(Self.resolvedURL($0)) }) { return true }
            return ((try? Self.recordingCandidates()) ?? []).contains {
                FileManager.default.isReadableFile(atPath: $0.path) && Self.isHistoryFile($0.resolvingSymlinksInPath())
            }
        }.value
        if revision == sourceRevision { historyAvailable = available }
        return hasVisibleEntries
    }

    private func applyHistory(_ scan: HistoryScan) -> [HistoryItem] {
        var changed = !scan.newEntries.isEmpty
        entries.append(contentsOf: scan.newEntries)
        for index in entries.indices {
            guard let match = scan.matches[entries[index].id] else { continue }
            if entries[index].path != match.url.path {
                entries[index].path = match.url.path
                entries[index].bookmark = match.movedBookmark
                changed = true
            }
            if entries[index].fingerprint != match.fingerprint {
                applyFingerprint(match.fingerprint, to: index)
                changed = true
            }
        }
        if changed {
            sourceRevision += 1
            scheduleSave()
        }
        if let error = scan.directoryError { report(error) }
        let result = recordings.compactMap { entry in scan.matches[entry.id].map { HistoryItem(entry: entry, url: $0.url) } }
        historyAvailable = !result.isEmpty
        return result
    }

    private nonisolated static func scanHistory(_ snapshot: [RecordingEntry]) -> HistoryScan {
        var scan = HistoryScan()
        var knownPaths = Set<URL>()
        var knownFiles = Set<FileIdentity>()
        for entry in snapshot {
            if Task.isCancelled { return scan }
            let url = resolvedURL(entry).standardizedFileURL.resolvingSymlinksInPath()
            knownPaths.insert(url)
            if let identity = fileIdentity(url) { knownFiles.insert(identity) }
            guard isHistoryFile(url) else { continue }
            let fingerprint = (try? RecordingEntry.Fingerprint(url)) ?? entry.fingerprint
            let bookmark = entry.path == url.path ? nil : try? url.bookmarkData(options: .minimalBookmark)
            scan.matches[entry.id] = HistoryFile(url: url, fingerprint: fingerprint, movedBookmark: bookmark)
        }
        do {
            for candidate in try recordingCandidates() {
                if Task.isCancelled { return scan }
                let url = candidate.standardizedFileURL.resolvingSymlinksInPath()
                guard knownPaths.insert(url).inserted, isHistoryFile(url) else { continue }
                if let identity = fileIdentity(url), !knownFiles.insert(identity).inserted { continue }
                guard let fingerprint = try? RecordingEntry.Fingerprint(url) else { continue }
                let date = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now
                let bookmark = try? url.bookmarkData(options: .minimalBookmark)
                let entry = RecordingEntry(id: UUID(), path: url.path, bookmark: bookmark,
                                           addedAt: date, recordedAt: date, fingerprint: fingerprint)
                scan.newEntries.append(entry)
                scan.matches[entry.id] = HistoryFile(url: url, fingerprint: fingerprint, movedBookmark: nil)
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // The directory is created by the first recording.
        } catch { scan.directoryError = error }
        return scan
    }

    private struct FileIdentity: Hashable {
        let file: NSObject
        let volume: NSObject
    }

    private nonisolated static func fileIdentity(_ url: URL) -> FileIdentity? {
        guard let values = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey, .volumeIdentifierKey]),
              let file = values.fileResourceIdentifier as? NSObject, let volume = values.volumeIdentifier as? NSObject
        else { return nil }
        return FileIdentity(file: file, volume: volume)
    }

    private nonisolated static func recordingCandidates() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: Self.recordingsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            .filter { $0.pathExtension.lowercased() == "mp4" }
    }

    @discardableResult
    func register(_ url: URL, discovered: Bool = false, frameRate: Int? = nil) throws -> RecordingEntry {
        guard VideoInput.supports(url) else { throw LibraryError.unsupported }
        let source = url.standardizedFileURL.resolvingSymlinksInPath()
        let fingerprint = try RecordingEntry.Fingerprint(source)
        let sourceIdentity = Self.fileIdentity(source)
        if let index = entries.indices.first(where: { index in
            let stored = Self.resolvedURL(entries[index])
            if stored.standardizedFileURL.resolvingSymlinksInPath() == source { return true }
            return sourceIdentity.map { $0 == Self.fileIdentity(stored) } ?? false
        }) {
            let sourceChanged = entries[index].path != source.path || entries[index].fingerprint != fingerprint
            if entries[index].fingerprint != fingerprint {
                applyFingerprint(fingerprint, to: index)
            }
            if let frameRate { entries[index].frameRate = frameRate }
            entries[index].path = source.path
            entries[index].bookmark = try? source.bookmarkData(options: .minimalBookmark)
            if sourceChanged { sourceDidChange() }
            scheduleSave()
            return entries[index]
        }
        let date = (try? source.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now
        let entry = RecordingEntry(id: UUID(), path: source.path,
            bookmark: try? source.bookmarkData(options: .minimalBookmark),
            addedAt: discovered ? date : .now, recordedAt: date, fingerprint: fingerprint, frameRate: frameRate)
        entries.append(entry)
        sourceDidChange()
        scheduleSave()
        return entry
    }

    private func applyFingerprint(_ fingerprint: RecordingEntry.Fingerprint, to index: Int) {
        entries[index].fingerprint = fingerprint
        entries[index].edits = nil
        entries[index].duration = nil
        entries[index].videoSize = nil
        entries[index].frameRate = nil
        entries[index].backdropPresetID = nil
    }

    private func sourceDidChange() {
        sourceRevision += 1
        historyAvailable = nil
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    func sourceURL(_ id: UUID) throws -> URL {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { throw LibraryError.unreadable }
        let url = Self.resolvedURL(entries[index])
        _ = try RecordingEntry.Fingerprint(url)
        if entries[index].path != url.path {
            entries[index].path = url.path
            entries[index].bookmark = try? url.bookmarkData(options: .minimalBookmark)
            sourceDidChange()
            scheduleSave()
        }
        return url
    }

    func checkedHistorySource(_ id: UUID) async throws -> URL {
        while !Task.isCancelled {
            guard let entry = entries.first(where: { $0.id == id }) else { throw LibraryError.unreadable }
            let revision = sourceRevision
            let url = try await Task.detached(priority: .userInitiated) {
                let url = Self.resolvedURL(entry)
                guard Self.isHistoryFile(url) else { throw LibraryError.unreadable }
                _ = try RecordingEntry.Fingerprint(url)
                return url
            }.value
            if revision == sourceRevision { return url }
        }
        throw CancellationError()
    }

    private nonisolated static func isHistoryFile(_ url: URL) -> Bool {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
        // A bookmark follows a file into the Trash as well as to ordinary folders.
        var relationship: FileManager.URLRelationship = .other
        try? FileManager.default.getRelationship(&relationship, of: .trashDirectory, in: .userDomainMask, toItemAt: url)
        return relationship != .contains
    }

    func settings(_ id: UUID) -> EditSettings {
        entries.first(where: { $0.id == id })?.edits ?? EditSettings()
    }

    func updateSettings(_ id: UUID, _ edits: EditSettings) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].edits = edits
        scheduleSave()
    }

    func updateMetadata(_ id: UUID, duration: Double, size: CGSize, frameRate: Int,
                        matching fingerprint: RecordingEntry.Fingerprint? = nil) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        if let fingerprint, entries[index].fingerprint != fingerprint { return }
        guard entries[index].duration != duration || entries[index].videoSize != size
            || entries[index].frameRate != frameRate else { return }
        entries[index].duration = duration
        entries[index].videoSize = size
        entries[index].frameRate = frameRate
        scheduleSave()
    }

    func flush() throws {
        saveTask?.cancel()
        saveTask = nil
        if let loadError { throw loadError }
        let data = try JSONEncoder().encode(Document(entries: entries))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        lastError = nil
    }

    private nonisolated static func resolvedURL(_ entry: RecordingEntry) -> URL {
        var stale = false
        if let bookmark = entry.bookmark,
           let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                              relativeTo: nil, bookmarkDataIsStale: &stale) {
            return url
        }
        return URL(filePath: entry.path)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(180))
                try self?.flush()
            } catch is CancellationError {
            } catch {
                self?.report(error)
            }
        }
    }

    func report(_ error: Error) {
        lastError = L10n.text("history.recording.saveError", ["detail": L10n.describe(error)])
        NotificationCenter.default.post(name: Self.issue, object: self)
    }
}
