import AppKit

@main struct VerifyHistory {
    private struct Catalog: Encodable {
        let version = 1
        let entries: [RecordingEntry]
    }

    @MainActor static func main() throws {
        func check(_ condition: Bool, file: StaticString = #file, line: UInt = #line) {
            precondition(condition, file: file, line: line)
        }
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: "kap2-history-\(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let first = directory.appending(path: "旧录制.mp4")
        let second = directory.appending(path: "Imported Video.mp4")
        let stateFile = directory.appending(path: "state/history.json")
        try Data("first source".utf8).write(to: first)
        try Data("second source".utf8).write(to: second)
        let library = RecordingLibrary(file: stateFile)
        let a = try library.register(first)
        let b = try library.register(second)
        let editsA = EditSettings(start: 0.5, end: 2.5, crop: CGRect(x: 32, y: 16, width: 320, height: 180),
                                  format: "gif", gifSide: 360, gifFPS: 8)
        let editsB = EditSettings(start: 1, end: 4, crop: CGRect(x: 0, y: 0, width: 240, height: 240),
                                  format: "mp4", gifSide: 480, gifFPS: 16)
        library.updateSettings(a.id, editsA)
        library.updateSettings(b.id, editsB)
        try library.flush()
        let legacyEntries = library.recordings.map { entry in
            var saved = entry
            saved.backdropPresetID = entry.id == a.id ? "graphite" : "ceramic"
            return saved
        }
        try JSONEncoder().encode(Catalog(entries: legacyEntries)).write(to: stateFile, options: .atomic)

        let reloaded = RecordingLibrary(file: stateFile)
        check(reloaded.settings(a.id) == editsA)
        check(reloaded.settings(b.id) == editsB)
        check(reloaded.recordings.first { $0.id == a.id }?.backdropPresetID == "graphite")
        check(try reloaded.register(first).id == a.id)
        let alias = directory.appending(path: "alias.mp4")
        try files.createSymbolicLink(at: alias, withDestinationURL: first)
        check(try reloaded.register(alias).id == a.id)
        let hardLink = directory.appending(path: "hard-link.mp4")
        try files.linkItem(at: first, to: hardLink)
        check(try reloaded.register(hardLink).id == a.id)
        check(try reloaded.register(first).id == a.id)
        try files.removeItem(at: hardLink)
        check(reloaded.recordings.count == 2)

        let moved = directory.appending(path: "Moved Video.mp4")
        try files.moveItem(at: second, to: moved)
        check(try reloaded.sourceURL(b.id).resolvingSymlinksInPath() == moved.resolvingSymlinksInPath())
        check(reloaded.settings(b.id) == editsB)
        try reloaded.flush()
        let afterMove = RecordingLibrary(file: stateFile)
        check(try afterMove.sourceURL(b.id).resolvingSymlinksInPath() == moved.resolvingSymlinksInPath())
        check(afterMove.settings(b.id) == editsB)
        check(afterMove.recordings.first { $0.id == b.id }?.backdropPresetID == "ceramic")

        try Data("replacement with different content".utf8).write(to: first, options: .atomic)
        let replaced = try afterMove.register(first)
        check(replaced.id == a.id)
        check(afterMove.settings(a.id) == EditSettings())
        check(replaced.backdropPresetID == nil)
        try afterMove.flush()
        try files.removeItem(at: moved)
        do {
            _ = try afterMove.sourceURL(b.id)
            preconditionFailure("Missing file was accepted")
        } catch {}

        let broken = directory.appending(path: "broken.json")
        let invalid = Data("invalid history".utf8)
        try invalid.write(to: broken)
        let unreadable = RecordingLibrary(file: broken)
        check(unreadable.lastError != nil)
        _ = try unreadable.register(first)
        do {
            try unreadable.flush()
            preconditionFailure("Corrupt state was overwritten")
        } catch {}
        check(try Data(contentsOf: broken) == invalid)
        print("PASS per-video edits, restart, deduplication, moved and replaced files, missing file, corrupt-state preservation")
        print("PASS legacy backdrop IDs remain readable and survive catalog writes and moves")
    }
}
