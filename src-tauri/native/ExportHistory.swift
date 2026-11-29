import AppKit

@MainActor
final class ExportHistory {
    static let shared = ExportHistory()
    static let changed = Notification.Name("Kap2ExportHistoryChanged")

    enum Status: String, Codable {
        case exporting, completed, canceled, failed, interrupted

        var title: String {
            switch self {
            case .exporting: "Exporting"
            case .completed: "Completed"
            case .canceled: "Canceled"
            case .failed: "Failed"
            case .interrupted: "Interrupted"
            }
        }
    }

    struct Entry: Codable, Identifiable {
        let id: UUID
        let source: URL
        let output: URL
        let format: VideoExport
        let date: Date
        var status = Status.exporting
        var detail: String?
    }

    private struct Actions {
        let cancel: () -> Void
        let retry: () -> Void
    }

    private let file: URL
    private var actions: [UUID: Actions] = [:]
    private(set) var entries: [Entry] = []
    private(set) var issue: String?
    private var canPersist = true

    init(file: URL = URL.applicationSupportDirectory.appending(path: "Kap2/exports.json")) {
        self.file = file
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))
                for index in entries.indices where entries[index].status == .exporting {
                    entries[index].status = .interrupted
                    entries[index].detail = "Open the original recording to export it again."
                }
            } catch {
                canPersist = false
                issue = "Could not read the saved export history. \(error.localizedDescription)"
            }
        }
    }

    func begin(_ id: UUID, source: URL, output: URL, format: VideoExport, cancel: @escaping () -> Void,
               retry: @escaping () -> Void) {
        entries.insert(Entry(id: id, source: source, output: output, format: format, date: .now), at: 0)
        actions[id] = Actions(cancel: cancel, retry: retry)
        persist()
    }

    func finish(_ id: UUID, status: Status, detail: String? = nil) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].status = status
        entries[index].detail = detail
        if status == .completed { actions[id] = nil }
        persist()
    }

    func progress(_ id: UUID, detail: String) {
        guard let index = entries.firstIndex(where: { $0.id == id && $0.status == .exporting }) else { return }
        entries[index].detail = detail
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    func canRetry(_ id: UUID) -> Bool { actions[id] != nil }
    func cancel(_ id: UUID) { actions[id]?.cancel() }
    func retry(_ id: UUID) { actions[id]?.retry() }

    private func persist() {
        defer { NotificationCenter.default.post(name: Self.changed, object: self) }
        guard canPersist else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: file, options: .atomic)
            issue = nil
        } catch { issue = "Could not save export history. \(error.localizedDescription)" }
    }
}

@MainActor
final class ExportHistoryWindow: NSWindowController {
    static let shared = ExportHistoryWindow()
    private let history = ExportHistory.shared
    private let rows = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "")

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 570, height: 408),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        setCenteredWindowTitle("Export History", on: window)
        window.minSize = NSSize(width: 440, height: 260)
        window.isReleasedWhenClosed = false
        window.center()

        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 8
        rows.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        rows.translatesAutoresizingMaskIntoConstraints = false
        let document = NSView()
        document.addSubview(rows)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 3

        let root = NSStackView(views: [scroll, status])
        root.orientation = .vertical
        root.alignment = .leading
        root.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        root.spacing = 8
        root.setHuggingPriority(.defaultLow, for: .vertical)
        window.contentView = root
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            rows.topAnchor.constraint(equalTo: document.topAnchor),
            rows.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            rows.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor),
            status.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -28)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: ExportHistory.changed, object: history)
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        reload()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func refresh() {
        if window?.isVisible == true { reload() }
    }

    private func reload() {
        for view in rows.arrangedSubviews {
            rows.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        status.stringValue = history.issue ?? ""
        status.isHidden = status.stringValue.isEmpty
        if history.entries.isEmpty {
            let empty = NSTextField(labelWithString: "No exports yet. Converted files will appear here.")
            empty.textColor = .secondaryLabelColor
            rows.addArrangedSubview(empty)
        }
        for entry in history.entries {
            let file = FileManager.default.isReadableFile(atPath: entry.output.path)
            let icon = ExportHistoryIcon(url: entry.status == .completed && file ? entry.output : nil)
            icon.image = NSWorkspace.shared.icon(forFile: entry.status == .completed && file ? entry.output.path : entry.source.path)
            icon.widthAnchor.constraint(equalToConstant: 32).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 32).isActive = true
            let title = NSTextField(labelWithString: entry.output.lastPathComponent)
            title.font = .systemFont(ofSize: 13, weight: .semibold)
            title.lineBreakMode = .byTruncatingMiddle
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let date = entry.date.formatted(.dateTime.month().day().hour().minute())
            let subtitle = NSTextField(labelWithString:
                [entry.format.title, entry.status.title, entry.status == .exporting ? entry.detail : nil, date]
                    .compactMap { $0 }.joined(separator: " · "))
            subtitle.textColor = .secondaryLabelColor
            subtitle.lineBreakMode = .byTruncatingTail
            subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let details = NSStackView(views: [title, subtitle])
            details.orientation = .vertical
            details.alignment = .leading
            details.spacing = 3
            let options = NSButton(image: NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "Export Actions")!,
                                   target: self, action: #selector(showActions(_:)))
            options.identifier = NSUserInterfaceItemIdentifier(entry.id.uuidString)
            options.setAccessibilityLabel("Actions for \(entry.output.lastPathComponent)")
            let row = Kap2SurfaceStack(views: [icon, details, options])
            row.alignment = .centerY
            row.spacing = 10
            row.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
            row.style(cornerRadius: 14)
            row.toolTip = entry.detail
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -28).isActive = true
        }
    }

    @objc private func showActions(_ button: NSButton) {
        guard let id = button.identifier.flatMap({ UUID(uuidString: $0.rawValue) }),
              let entry = history.entries.first(where: { $0.id == id }) else { return }
        let menu = NSMenu()
        func action(_ title: String, _ selector: Selector) {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = self
            item.representedObject = id
            menu.addItem(item)
        }
        if entry.status == .exporting { action("Cancel Export", #selector(cancel(_:))) }
        if entry.status != .completed && entry.status != .exporting && history.canRetry(id) {
            action("Retry…", #selector(retry(_:)))
        }
        if entry.status == .completed, FileManager.default.isReadableFile(atPath: entry.output.path) {
            action("Open", #selector(open(_:)))
            action("Copy File", #selector(copy(_:)))
            action("Show in Finder", #selector(reveal(_:)))
        }
        action("Open Original", #selector(openOriginal(_:)))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }

    private func entry(_ sender: NSMenuItem) -> ExportHistory.Entry? {
        sender.representedObject.flatMap { $0 as? UUID }
            .flatMap { id in history.entries.first { $0.id == id } }
    }

    @objc private func cancel(_ sender: NSMenuItem) { if let entry = entry(sender) { history.cancel(entry.id) } }
    @objc private func retry(_ sender: NSMenuItem) { if let entry = entry(sender) { history.retry(entry.id) } }
    @objc private func open(_ sender: NSMenuItem) { if let entry = entry(sender) { NSWorkspace.shared.open(entry.output) } }
    @objc private func reveal(_ sender: NSMenuItem) {
        if let entry = entry(sender) { NSWorkspace.shared.activateFileViewerSelecting([entry.output]) }
    }
    @objc private func copy(_ sender: NSMenuItem) {
        guard let entry = entry(sender) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        _ = pasteboard.writeObjects([entry.output as NSURL])
    }
    @objc private func openOriginal(_ sender: NSMenuItem) {
        if let entry = entry(sender) { Recorder.shared.openOriginal(entry.source) }
    }
}

@MainActor
private final class ExportHistoryIcon: NSImageView, NSDraggingSource {
    private let url: URL?

    init(url: URL?) {
        self.url = url
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDragged(with event: NSEvent) {
        guard let url, let image else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

@_cdecl("kap2_show_export_history")
@MainActor
func kap2ShowExportHistory() { ExportHistoryWindow.shared.present() }
