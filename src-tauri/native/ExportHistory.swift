import AppKit

@MainActor
final class ExportHistory {
    static let shared = ExportHistory()
    static let changed = Notification.Name("Kap2ExportHistoryChanged")

    enum Status: String, Codable {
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

    var visibleEntries: [Entry] { entries.filter(Self.isVisible) }
    var hasVisibleEntries: Bool { entries.contains(where: Self.isVisible) }

    private static func isVisible(_ entry: Entry) -> Bool {
        if entry.status == .exporting { return true }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: entry.output.path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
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
        defer { NotificationCenter.default.post(name: Self.changed, object: self) }
        guard canPersist else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: file, options: .atomic)
            issue = nil
        } catch { issue = L10n.text("history.export.saveError", ["detail": L10n.describe(error)]) }
    }
}

@MainActor
final class ExportHistoryWindow: NSWindowController {
    static let shared = ExportHistoryWindow()
    private let history = ExportHistory.shared
    private let rows = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private static let iconActionWidth: CGFloat = 34

    private enum Action: Int {
        case open, reveal, copy, openOriginal, cancel, retry

        var title: String {
            switch self {
            case .open: L10n.text("common.open")
            case .reveal: L10n.text("common.revealInFinder")
            case .copy: L10n.text("common.copyFile")
            case .openOriginal: L10n.text("history.export.openOriginal")
            case .cancel: L10n.text("export.cancel")
            case .retry: L10n.text("common.retry")
            }
        }
    }

    private init() {
        let window = makeHistoryWindow(L10n.text("history.export.title"))
        super.init(window: window)

        let windowInset: CGFloat = 14
        let horizontalInsets = 2 * windowInset
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 8
        rows.edgeInsets = NSEdgeInsets(top: windowInset, left: windowInset, bottom: 0, right: windowInset)
        rows.translatesAutoresizingMaskIntoConstraints = false
        let document = HistoryDocumentView()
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
        root.alignment = .centerX
        root.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: windowInset, right: 0)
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
            status.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -horizontalInsets)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: ExportHistory.changed, object: history)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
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
        let horizontalInsets = rows.edgeInsets.left + rows.edgeInsets.right
        let entries = history.visibleEntries
        if entries.isEmpty {
            let empty = NSTextField(labelWithString: L10n.text("history.export.empty"))
            empty.textColor = .secondaryLabelColor
            rows.addArrangedSubview(empty)
        }
        for entry in entries {
            let hasOutput = outputAvailable(entry)
            let icon = ExportHistoryIcon(url: hasOutput ? entry.output : nil)
            icon.image = NSWorkspace.shared.icon(forFile: hasOutput ? entry.output.path : entry.source.path)
            icon.widthAnchor.constraint(equalToConstant: 32).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 32).isActive = true
            let title = NSTextField(labelWithString: entry.output.lastPathComponent)
            title.font = .systemFont(ofSize: 13, weight: .semibold)
            title.lineBreakMode = .byTruncatingMiddle
            title.toolTip = title.stringValue
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let date = historyTimestamp(entry.date)
            let subtitle = NSTextField(labelWithString:
                [entry.format.title, entry.status.title, entry.status == .exporting ? entry.displayDetail : nil, date]
                    .compactMap { $0 }.joined(separator: " · "))
            subtitle.textColor = .secondaryLabelColor
            subtitle.lineBreakMode = .byTruncatingTail
            subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let details = NSStackView(views: [title, subtitle])
            details.orientation = .vertical
            details.alignment = .leading
            details.distribution = .fill
            details.spacing = 3
            let actions = availableActions(for: entry, hasOutput: hasOutput)
            var buttons = actions.inline.map { actionButton($0, for: entry) }
            if !actions.more.isEmpty {
                let options = NSButton(title: "", target: self, action: #selector(showActions(_:)))
                options.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: L10n.text("common.moreActions"))
                options.imagePosition = .imageOnly
                options.identifier = NSUserInterfaceItemIdentifier(entry.id.uuidString)
                options.controlSize = .small
                options.setContentCompressionResistancePriority(.required, for: .horizontal)
                options.widthAnchor.constraint(equalToConstant: Self.iconActionWidth).isActive = true
                options.toolTip = L10n.text("common.moreActions")
                options.setAccessibilityLabel(L10n.text("history.export.moreFor", ["filename": entry.output.lastPathComponent]))
                buttons.append(options)
            }
            let controls = NSStackView(views: buttons)
            controls.spacing = 6
            controls.alignment = .centerY
            controls.distribution = .fill
            controls.translatesAutoresizingMaskIntoConstraints = false
            let actionColumn = NSView()
            actionColumn.addSubview(controls)
            let row = Kap2SurfaceStack(views: [icon, details, actionColumn])
            row.distribution = .fill
            row.alignment = .centerY
            row.spacing = 10
            row.setCustomSpacing(24, after: details)
            row.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
            row.style(cornerRadius: 14)
            row.toolTip = entry.displayDetail
            rows.addArrangedSubview(row)
            NSLayoutConstraint.activate([
                row.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -horizontalInsets),
                title.widthAnchor.constraint(equalTo: details.widthAnchor),
                subtitle.widthAnchor.constraint(equalTo: details.widthAnchor),
                actionColumn.widthAnchor.constraint(equalToConstant: 144),
                controls.leadingAnchor.constraint(greaterThanOrEqualTo: actionColumn.leadingAnchor),
                controls.trailingAnchor.constraint(equalTo: actionColumn.trailingAnchor),
                controls.topAnchor.constraint(equalTo: actionColumn.topAnchor),
                controls.bottomAnchor.constraint(equalTo: actionColumn.bottomAnchor)
            ])
        }
    }

    private func outputAvailable(_ entry: ExportHistory.Entry) -> Bool {
        entry.status == .completed && FileManager.default.isReadableFile(atPath: entry.output.path)
    }

    private func availableActions(for entry: ExportHistory.Entry, hasOutput: Bool) -> (inline: [Action], more: [Action]) {
        if hasOutput { return ([.open, .reveal], [.copy, .openOriginal]) }
        if entry.status == .exporting { return ([.cancel], [.openOriginal]) }
        if entry.status != .completed, history.canRetry(entry.id) { return ([.retry], [.openOriginal]) }
        return ([.openOriginal], [])
    }

    private func actionButton(_ action: Action, for entry: ExportHistory.Entry) -> NSButton {
        let button = NSButton(title: action.title, target: self, action: #selector(performButtonAction(_:)))
        if action == .reveal, let image = NSImage(systemSymbolName: "folder", accessibilityDescription: action.title) {
            button.image = image
            button.imagePosition = .imageOnly
            button.widthAnchor.constraint(equalToConstant: Self.iconActionWidth).isActive = true
        }
        button.controlSize = .small
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.identifier = NSUserInterfaceItemIdentifier(entry.id.uuidString)
        button.tag = action.rawValue
        button.toolTip = action.title
        button.setAccessibilityLabel(L10n.text("history.export.actionFor", ["action": action.title, "filename": entry.output.lastPathComponent]))
        return button
    }

    @objc private func showActions(_ button: NSButton) {
        guard let entry = entry(for: button) else { return }
        let actions = availableActions(for: entry, hasOutput: outputAvailable(entry)).more
        guard !actions.isEmpty else { reload(); return }
        let menu = NSMenu()
        for action in actions {
            let item = NSMenuItem(title: action.title, action: #selector(performMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = action.rawValue
            item.representedObject = entry.id
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }

    private func entry(for button: NSButton) -> ExportHistory.Entry? {
        guard let id = button.identifier.flatMap({ UUID(uuidString: $0.rawValue) }) else { return nil }
        return history.entries.first { $0.id == id }
    }

    @objc private func performButtonAction(_ button: NSButton) {
        guard let entry = entry(for: button), let action = Action(rawValue: button.tag) else { return }
        perform(action, for: entry)
    }

    @objc private func performMenuAction(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID, let entry = history.entries.first(where: { $0.id == id }),
              let action = Action(rawValue: item.tag) else { return }
        perform(action, for: entry)
    }

    private func perform(_ action: Action, for entry: ExportHistory.Entry) {
        let actions = availableActions(for: entry, hasOutput: outputAvailable(entry))
        guard actions.inline.contains(action) || actions.more.contains(action) else {
            reload()
            status.stringValue = L10n.text("history.export.actionUnavailable")
            status.isHidden = false
            return
        }
        switch action {
        case .open: NSWorkspace.shared.open(entry.output)
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting([entry.output])
        case .copy:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            _ = pasteboard.writeObjects([entry.output as NSURL])
        case .openOriginal: Recorder.shared.openOriginal(entry.source)
        case .cancel: history.cancel(entry.id)
        case .retry: history.retry(entry.id)
        }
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
