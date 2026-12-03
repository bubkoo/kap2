import AppKit
import UniformTypeIdentifiers

enum VideoInput {
    static let extensions = ["mp4", "mov", "m4v"]
    static var contentTypes: [UTType] { extensions.compactMap { UTType(filenameExtension: $0) } }
    static func supports(_ url: URL) -> Bool { url.isFileURL && extensions.contains(url.pathExtension.lowercased()) }
}

struct EditSettings: Codable, Equatable {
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

struct RecordingEntry: Codable, Identifiable {
    struct Fingerprint: Codable, Equatable {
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
}

enum LibraryError: LocalizedError {
    case unreadable, unsupported

    var errorDescription: String? {
        switch self {
        case .unreadable: "Video unavailable. Check its location and file permissions."
        case .unsupported: "Please choose an MP4, MOV, or M4V video file."
        }
    }
}

@MainActor
final class RecordingLibrary {
    static let shared = RecordingLibrary()
    static let changed = Notification.Name("Kap2RecordingLibraryChanged")
    static let issue = Notification.Name("Kap2RecordingLibraryIssue")
    static let recordingsDirectory = URL.moviesDirectory.appending(path: "Kap2", directoryHint: .isDirectory)

    private struct Document: Codable {
        var version = 1
        var entries: [RecordingEntry]
    }

    private let file: URL
    private var entries: [RecordingEntry] = []
    private var saveTask: Task<Void, Never>?
    private var loadError: Error?
    private(set) var lastError: String?

    var recordings: [RecordingEntry] { entries.sorted { $0.addedAt > $1.addedAt } }

    var hasVisibleEntries: Bool {
        if entries.reversed().contains(where: { historyURL(for: $0) != nil }) { return true }
        guard let candidates = try? recordingCandidates() else { return false }
        return candidates.contains { url in
            let source = url.standardizedFileURL.resolvingSymlinksInPath()
            return FileManager.default.isReadableFile(atPath: source.path) && isHistoryFile(source)
        }
    }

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
            lastError = "Could not load saved history. The existing settings file has been preserved. \(error.localizedDescription)"
        }
    }

    func scanRecordings() {
        do {
            for url in try recordingCandidates() {
                _ = try? register(url, discovered: true)
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // The directory is created by the first recording.
        } catch {
            report(error)
        }
    }

    private func recordingCandidates() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: Self.recordingsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            .filter { $0.pathExtension.lowercased() == "mp4" }
    }

    @discardableResult
    func register(_ url: URL, discovered: Bool = false, frameRate: Int? = nil) throws -> RecordingEntry {
        guard VideoInput.supports(url) else { throw LibraryError.unsupported }
        let source = url.standardizedFileURL.resolvingSymlinksInPath()
        let fingerprint = try RecordingEntry.Fingerprint(source)
        let identityKeys: Set<URLResourceKey> = [.fileResourceIdentifierKey, .volumeIdentifierKey]
        let sourceValues = try source.resourceValues(forKeys: identityKeys)
        let sourceIdentity = sourceValues.fileResourceIdentifier as? NSObject
        let sourceVolume = sourceValues.volumeIdentifier as? NSObject
        if let index = entries.indices.first(where: { index in
            let stored = resolvedURL(entries[index])
            if stored.standardizedFileURL.resolvingSymlinksInPath() == source { return true }
            let storedValues = try? stored.resourceValues(forKeys: identityKeys)
            let identity = storedValues?.fileResourceIdentifier as? NSObject
            let volume = storedValues?.volumeIdentifier as? NSObject
            return sourceIdentity != nil && sourceVolume != nil && sourceIdentity == identity && sourceVolume == volume
        }) {
            if entries[index].fingerprint != fingerprint {
                entries[index].fingerprint = fingerprint
                entries[index].edits = nil
                entries[index].duration = nil
                entries[index].videoSize = nil
                entries[index].frameRate = nil
            }
            if let frameRate { entries[index].frameRate = frameRate }
            entries[index].path = source.path
            entries[index].bookmark = try? source.bookmarkData(options: .minimalBookmark)
            scheduleSave()
            return entries[index]
        }
        let date = (try? source.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now
        let entry = RecordingEntry(id: UUID(), path: source.path,
            bookmark: try? source.bookmarkData(options: .minimalBookmark),
            addedAt: discovered ? date : .now, recordedAt: date, fingerprint: fingerprint, frameRate: frameRate)
        entries.append(entry)
        scheduleSave()
        NotificationCenter.default.post(name: Self.changed, object: self)
        return entry
    }

    func sourceURL(_ id: UUID) throws -> URL {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { throw LibraryError.unreadable }
        let url = resolvedURL(entries[index])
        _ = try RecordingEntry.Fingerprint(url)
        if entries[index].path != url.path {
            entries[index].path = url.path
            entries[index].bookmark = try? url.bookmarkData(options: .minimalBookmark)
            scheduleSave()
        }
        return url
    }

    func historyURL(for entry: RecordingEntry) -> URL? {
        let url = resolvedURL(entry)
        return isHistoryFile(url) ? url : nil
    }

    private func isHistoryFile(_ url: URL) -> Bool {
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

    func updateMetadata(_ id: UUID, duration: Double, size: CGSize, frameRate: Int) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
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

    private func resolvedURL(_ entry: RecordingEntry) -> URL {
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
        lastError = "Could not save or load history settings. \(error.localizedDescription)"
        NotificationCenter.default.post(name: Self.issue, object: self)
    }
}
