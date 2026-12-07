import AppKit

@MainActor
class FileDropView: NSView {
    var onDrop: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        wantsLayer = true
        layer?.cornerRadius = 20
    }

    required init?(coder: NSCoder) { nil }

    private func urls(_ sender: any NSDraggingInfo) -> [URL] {
        let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [NSURL] ?? []
        return files.map { $0 as URL }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let valid = urls(sender).contains(where: VideoInput.supports)
        layer?.borderWidth = valid ? 2 : 0
        layer?.borderColor = NSColor.systemPurple.cgColor
        return valid ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { layer?.borderWidth = 0 }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        layer?.borderWidth = 0
        let files = urls(sender)
        guard !files.isEmpty else { return false }
        onDrop?(files)
        return true
    }
}
