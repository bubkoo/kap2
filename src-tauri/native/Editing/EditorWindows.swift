import Foundation

@MainActor
final class EditorWindows {
    private var editors: [UUID: Editor] = [:]
    private let onImport: ([URL]) -> Void

    init(onImport: @escaping ([URL]) -> Void) { self.onImport = onImport }

    func open(_ url: URL, onReady: ((Editor) -> Void)?) throws {
        let entry = try RecordingLibrary.shared.register(url)
        let id = entry.id
        if let editor = editors[id] {
            if editor.uses(entry) {
                editor.present()
                if let onReady { editor.whenReady(onReady) }
                return
            }
            editor.closeForChangedSource(entry)
        }
        let editor = Editor()
        editor.onImport = onImport
        editor.onClose = { [weak self, weak editor] in
            guard let self, let editor, editors[id] === editor else { return }
            editors[id] = nil
        }
        editors[id] = editor
        editor.showRecording(entry)
        if let onReady { editor.whenReady(onReady) }
    }
}
