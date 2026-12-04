import AppKit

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

@MainActor
final class ExportHistoryWindow: NSWindowController {
    static let shared = ExportHistoryWindow()
    private let history: ExportHistory
    private let list = HistoryTable(rowHeight: 52, spacing: 8, topInset: 14)
    private let status = NSTextField(wrappingLabelWithString: "")
    private var validatedKeys: [ExportHistory.FileKey]?
    private var pendingKeys: [ExportHistory.FileKey]?
    private var checkTask: Task<Void, Never>?
    private var outputs: [ExportHistory.FileKey: Bool] = [:]
    private var entries: [UUID: ExportHistory.Entry] = [:]
    private var icons: [VideoExport: NSImage] = [:]
    private var actionIssue: String?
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

        var shortcut: DesktopShortcut? {
            switch self {
            case .open: .accept
            case .reveal: .refresh
            case .copy: .copy
            default: nil
            }
        }
    }

    init(history: ExportHistory = .shared) {
        self.history = history
        let window = makeHistoryWindow(L10n.text("history.export.title"))
        super.init(window: window)

        let windowInset: CGFloat = 14
        let horizontalInsets = 2 * windowInset
        list.bindRow = { [weak self] id, reused in self?.bindRow(id, reused: reused) }
        list.onShortcut = { [weak self] id, event in
            guard let self, let entry = entries[id], outputs[entry.fileKey] == true,
                  let action = [Action.open, .copy, .reveal].first(where: { $0.shortcut?.matches(event) == true })
            else { return false }
            perform(action, for: id)
            return true
        }
        window.historyTable = list
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 3
        updateStatus()

        let root = NSStackView(views: [list, status])
        root.orientation = .vertical
        root.alignment = .centerX
        root.edgeInsets = NSEdgeInsets(top: 0, left: windowInset, bottom: windowInset, right: windowInset)
        root.spacing = 8
        root.setHuggingPriority(.defaultLow, for: .vertical)
        window.contentView = root
        NSLayoutConstraint.activate([
            list.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -horizontalInsets),
            status.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -horizontalInsets)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(historyChanged),
                                               name: ExportHistory.changed, object: history)
        NotificationCenter.default.addObserver(self, selector: #selector(windowFocused),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosing),
                                               name: NSWindow.willCloseNotification, object: window)
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        if window?.isVisible == false {
            actionIssue = nil
            updateStatus()
            list.showLoading()
        }
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        refresh(force: true)
    }

    @objc private func historyChanged() { refresh() }
    @objc private func windowFocused() { refresh(force: true) }

    @objc private func windowClosing() {
        checkTask?.cancel()
        checkTask = nil
        pendingKeys = nil
    }

    private func refresh(force: Bool = false) {
        guard window?.isVisible == true else { return }
        let keys = history.entries.map(\.fileKey)
        guard keys != pendingKeys else { return }
        if !force, keys == validatedKeys {
            updateRows()
            return
        }
        checkTask?.cancel()
        pendingKeys = keys
        checkTask = Task { [weak self, history] in
            let checked = await history.checkFiles(keys)
            guard !Task.isCancelled, let self else { return }
            pendingKeys = nil
            checkTask = nil
            validatedKeys = keys
            outputs = checked
            updateRows()
        }
    }

    private func updateRows() {
        var seen = Set<UUID>()
        let rows = history.entries.filter { outputs[$0.fileKey] != nil && seen.insert($0.id).inserted }
        entries = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        list.update(rows.map(\.id), emptyMessage: L10n.text("history.export.empty"))
        updateStatus()
    }

    private func updateStatus() {
        status.stringValue = actionIssue ?? history.issue ?? ""
        status.isHidden = status.stringValue.isEmpty
    }

    private func bindRow(_ id: UUID, reused: HistoryRow?) -> HistoryRow? {
        guard let entry = entries[id] else { return nil }
        let available = outputs[entry.fileKey] == true
        let row = reused as? Row ?? Row(id)
        let actions = availableActions(for: entry, hasOutput: available)
        let title = entry.output.lastPathComponent
        if row.entryID != id || row.title.stringValue != title || row.actions != actions.inline || row.menuActions != actions.more {
            var buttons = actions.inline.map { actionButton($0, for: entry) }
            if !actions.more.isEmpty {
                let more = Kap2ActionButton(title: "", target: self, action: #selector(showActions(_:)))
                more.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: L10n.text("common.moreActions"))
                more.imagePosition = .imageOnly
                more.identifier = NSUserInterfaceItemIdentifier(id.uuidString)
                more.controlSize = .small
                more.setContentCompressionResistancePriority(.required, for: .horizontal)
                more.widthAnchor.constraint(equalToConstant: Self.iconActionWidth).isActive = true
                more.toolTip = L10n.text("common.moreActions")
                more.setAccessibilityLabel(L10n.text("history.export.moreFor", ["filename": title]))
                buttons.append(more)
            }
            row.bindActions(buttons, inline: actions.inline, more: actions.more)
        }
        let icon = icons[entry.format] ?? NSWorkspace.shared.icon(for: entry.format.contentType)
        icons[entry.format] = icon
        let subtitle = [entry.format.title, entry.status.title, entry.status == .exporting ? entry.displayDetail : nil,
                        historyTimestamp(entry.date)].compactMap { $0 }.joined(separator: " · ")
        row.configure(id: id, title: title, detail: subtitle, icon: icon,
                      output: available ? entry.output : nil, tooltip: entry.displayDetail)
        return row
    }

    private func availableActions(for entry: ExportHistory.Entry, hasOutput: Bool) -> (inline: [Action], more: [Action]) {
        if hasOutput { return ([.open, .reveal], [.copy, .openOriginal]) }
        if entry.status == .exporting { return ([.cancel], [.openOriginal]) }
        if entry.status != .completed, history.canRetry(entry.id) { return ([.retry], [.openOriginal]) }
        return ([.openOriginal], [])
    }

    private func actionButton(_ action: Action, for entry: ExportHistory.Entry) -> NSButton {
        let button = Kap2ActionButton(title: action.title, target: self, action: #selector(performButtonAction(_:)))
        if action == .reveal, let image = NSImage(systemSymbolName: "folder", accessibilityDescription: action.title) {
            button.image = image
            button.imagePosition = .imageOnly
            button.widthAnchor.constraint(equalToConstant: Self.iconActionWidth).isActive = true
        }
        button.controlSize = .small
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.identifier = NSUserInterfaceItemIdentifier(entry.id.uuidString)
        button.tag = action.rawValue
        button.toolTip = action.shortcut?.tooltip(action.title) ?? action.title
        button.setAccessibilityLabel(L10n.text("history.export.actionFor", ["action": action.title, "filename": entry.output.lastPathComponent]))
        return button
    }

    @objc private func showActions(_ button: NSButton) {
        guard let id = buttonID(button), let entry = entries[id] else { return }
        let actions = availableActions(for: entry, hasOutput: outputs[entry.fileKey] == true).more
        guard !actions.isEmpty else { return }
        let menu = NSMenu()
        for action in actions {
            let item = NSMenuItem(title: action.title, action: #selector(performMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = action.rawValue
            item.representedObject = id
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }

    private func buttonID(_ button: NSButton) -> UUID? {
        button.identifier.flatMap { UUID(uuidString: $0.rawValue) }
    }

    @objc private func performButtonAction(_ button: NSButton) {
        guard let id = buttonID(button), let action = Action(rawValue: button.tag) else { return }
        perform(action, for: id)
    }

    @objc private func performMenuAction(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID, let action = Action(rawValue: item.tag) else { return }
        perform(action, for: id)
    }

    private func perform(_ action: Action, for id: UUID) {
        guard let entry = history.entries.first(where: { $0.id == id }) else { return }
        let key = entry.fileKey
        let actions = availableActions(for: entry, hasOutput: outputs[key] == true)
        guard actions.inline.contains(action) || actions.more.contains(action) else {
            showUnavailableAction()
            return
        }
        switch action {
        case .open, .reveal, .copy:
            Task { [weak self] in
                let available = await Task.detached(priority: .userInitiated) { key.check() == true }.value
                guard let self, window?.isVisible == true else { return }
                guard available, history.entries.contains(where: { $0.fileKey == key }) else {
                    showUnavailableAction()
                    return
                }
                switch action {
                case .open: NSWorkspace.shared.open(key.output)
                case .reveal: NSWorkspace.shared.activateFileViewerSelecting([key.output])
                case .copy:
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    _ = pasteboard.writeObjects([key.output as NSURL])
                default: break
                }
            }
        case .openOriginal: Recorder.shared.openOriginal(entry.source)
        case .cancel: history.cancel(id)
        case .retry: history.retry(id)
        }
    }

    private func showUnavailableAction() {
        actionIssue = L10n.text("history.export.actionUnavailable")
        updateStatus()
        refresh(force: true)
    }

    private final class Row: HistoryRow {
        let title = NSTextField(labelWithString: "")
        private let detail = NSTextField(labelWithString: "")
        private let icon = ExportHistoryIcon()
        private let controls = NSStackView()
        private(set) var actions: [Action] = []
        private(set) var menuActions: [Action] = []

        override init(_ id: UUID, views: [NSView] = []) {
            super.init(id, views: views)
            title.font = .systemFont(ofSize: 13, weight: .semibold)
            title.lineBreakMode = .byTruncatingMiddle
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            detail.textColor = .secondaryLabelColor
            detail.lineBreakMode = .byTruncatingTail
            detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let details = NSStackView(views: [title, detail])
            details.orientation = .vertical
            details.alignment = .leading
            details.spacing = 3
            controls.spacing = 6
            controls.alignment = .centerY
            controls.translatesAutoresizingMaskIntoConstraints = false
            let actionColumn = NSView()
            actionColumn.addSubview(controls)
            for subview in [icon as NSView, details, actionColumn] { addArrangedSubview(subview) }
            alignment = .centerY
            spacing = 10
            setCustomSpacing(24, after: details)
            edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
            style(cornerRadius: 14)
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: 32),
                icon.heightAnchor.constraint(equalToConstant: 32),
                title.widthAnchor.constraint(equalTo: details.widthAnchor),
                detail.widthAnchor.constraint(equalTo: details.widthAnchor),
                actionColumn.widthAnchor.constraint(equalToConstant: 144),
                controls.leadingAnchor.constraint(greaterThanOrEqualTo: actionColumn.leadingAnchor),
                controls.trailingAnchor.constraint(equalTo: actionColumn.trailingAnchor),
                controls.topAnchor.constraint(equalTo: actionColumn.topAnchor),
                controls.bottomAnchor.constraint(equalTo: actionColumn.bottomAnchor)
            ])
        }

        required init?(coder: NSCoder) { nil }

        func bindActions(_ buttons: [NSButton], inline: [Action], more: [Action]) {
            actions = inline
            menuActions = more
            controls.setViews(buttons, in: .leading)
        }

        func configure(id: UUID, title: String, detail: String, icon: NSImage, output: URL?, tooltip: String?) {
            entryID = id
            self.title.stringValue = title
            self.title.toolTip = title
            self.detail.stringValue = detail
            self.icon.image = icon
            self.icon.url = output
            toolTip = tooltip
            setAccessibilityLabel(title)
        }
    }
}

@MainActor
private final class ExportHistoryIcon: NSImageView, NSDraggingSource {
    var url: URL? {
        didSet {
            if oldValue != url { window?.invalidateCursorRects(for: self) }
        }
    }

    init() {
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
    }

    required init?(coder: NSCoder) { nil }

    override func resetCursorRects() {
        super.resetCursorRects()
        let rect = cursorHitRect
        if url != nil, image != nil, !rect.isEmpty { addCursorRect(rect, cursor: .openHand) }
    }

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
