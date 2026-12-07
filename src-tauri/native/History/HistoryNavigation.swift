import AppKit

@MainActor
class HistoryRow: Kap2SurfaceStack {
    var entryID: UUID
    var onShortcut: ((NSEvent) -> Bool)?
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            updateSelection()
            setAccessibilitySelected(isSelected)
        }
    }

    init(_ entryID: UUID, views: [NSView] = []) {
        self.entryID = entryID
        super.init(frame: .zero)
        for view in views { addArrangedSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if isSelected { updateSelection() }
    }

    private func updateSelection() {
        if isSelected {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.68).cgColor
            }
        } else {
            style(cornerRadius: layer?.cornerRadius ?? 0)
        }
    }
}

@MainActor
private final class HistoryScrollView: NSScrollView {
    override func tile() {
        super.tile()
        // Keep the card viewport centered with space for the native scroller at the edge.
        let inset = min(HistoryTable.cardInset, bounds.width / 2)
        var viewport = contentView.frame
        viewport.origin.x = bounds.minX + inset
        viewport.size.width = bounds.width - 2 * inset
        if contentView.frame != viewport { contentView.frame = viewport }
    }
}

@MainActor
final class HistoryTable: NSView, NSTableViewDataSource, NSTableViewDelegate {
    static let cardInset = max(NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay),
                               NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)) + 6

    private let scroll = HistoryScrollView()
    private let table = NSTableView()
    private let message = NSTextField(wrappingLabelWithString: L10n.text("common.loading"))
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("HistoryEntry"))
    private let selectsFirstRow: Bool
    private let rowAspectRatio: CGFloat?
    private var ids: [UUID] = []
    private var reloading = false
    private var viewportUpdatePending = false
    var bindRow: ((UUID, HistoryRow?) -> HistoryRow?)?
    var onVisibleRows: (([UUID]) -> Void)?
    var onSelectionChange: (() -> Void)?
    var onShortcut: ((UUID, NSEvent) -> Bool)?

    init(rowHeight: CGFloat, spacing: CGFloat, topInset: CGFloat, selectsFirstRow: Bool = false,
         rowAspectRatio: CGFloat? = nil, scrollerSize: NSControl.ControlSize = .regular) {
        self.selectsFirstRow = selectsFirstRow
        self.rowAspectRatio = rowAspectRatio
        super.init(frame: .zero)
        table.headerView = nil
        table.style = .plain
        table.usesAutomaticRowHeights = false
        table.rowHeight = rowHeight
        table.intercellSpacing = NSSize(width: 0, height: spacing)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.autoresizingMask = [.width]
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.delegate = self
        table.dataSource = self

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.verticalScroller?.controlSize = scrollerSize
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.isHidden = true
        message.textColor = .secondaryLabelColor
        for view in [scroll as NSView, message] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: topInset),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            message.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.cardInset),
            message.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Self.cardInset),
            message.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: topInset)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        guard let rowAspectRatio else { return }
        let height = (bounds.width - 2 * Self.cardInset) / rowAspectRatio
        if height > 0, height != table.rowHeight { table.rowHeight = height }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        viewportChanged()
    }

    private var visibleRows: Range<Int> {
        let range = table.rows(in: scroll.documentVisibleRect)
        guard range.location != NSNotFound, range.location < ids.count else { return 0..<0 }
        return range.location..<min(ids.count, range.location + range.length)
    }

    var selectedID: UUID? { ids.indices.contains(table.selectedRow) ? ids[table.selectedRow] : nil }

    func showLoading() {
        scroll.isHidden = true
        message.stringValue = L10n.text("common.loading")
        message.isHidden = false
    }

    func update(_ newIDs: [UUID], emptyMessage: String) {
        if newIDs != ids {
            let selection = selectedID
            let top = visibleRows.first
            let anchor = top.map { ids[$0] }
            let offset = top.map { scroll.documentVisibleRect.minY - table.rect(ofRow: $0).minY } ?? 0
            reloading = true
            ids = newIDs
            table.reloadData()
            table.deselectAll(nil)
            let row = selection.flatMap { ids.firstIndex(of: $0) } ?? (selectsFirstRow ? ids.indices.first : nil)
            if let row { select(row) }
            if let top, !ids.isEmpty {
                let row = anchor.flatMap { ids.firstIndex(of: $0) } ?? min(top, ids.count - 1)
                let rect = CGRect(origin: CGPoint(x: 0, y: table.rect(ofRow: row).minY + offset),
                                  size: scroll.contentView.bounds.size)
                scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(rect).origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            reloading = false
        } else {
            refreshVisibleRows()
        }
        scroll.isHidden = ids.isEmpty
        message.stringValue = emptyMessage
        message.isHidden = !ids.isEmpty
        viewportChanged()
    }

    func refreshVisibleRows() {
        for row in visibleRows { refresh(row: row) }
    }

    func refresh(_ id: UUID) {
        if let row = visibleRows.first(where: { ids[$0] == id }) { refresh(row: row) }
    }

    private func refresh(row: Int) {
        if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? HistoryRow {
            _ = bindRow?(ids[row], cell)
            cell.isSelected = table.selectedRow == row
        }
    }

    @objc private func viewportChanged() {
        guard !viewportUpdatePending else { return }
        viewportUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            viewportUpdatePending = false
            onVisibleRows?(window == nil || scroll.isHiddenOrHasHiddenAncestor ? [] : visibleRows.map { ids[$0] })
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { ids.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let reused = table.makeView(withIdentifier: column.identifier, owner: self) as? HistoryRow
        let cell = bindRow?(ids[row], reused)
        cell?.identifier = column.identifier
        cell?.isSelected = table.selectedRow == row
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        table.enumerateAvailableRowViews { _, row in
            if let cell = self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? HistoryRow {
                cell.isSelected = self.table.selectedRow == row
            }
        }
        if !reloading {
            onSelectionChange?()
            viewportChanged()
        }
    }

    private func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    func select(at point: NSPoint) {
        guard !scroll.isHiddenOrHasHiddenAncestor else { return }
        let location = table.convert(point, from: nil)
        guard table.visibleRect.contains(location) else { return }
        let row = table.row(at: location)
        if ids.indices.contains(row) { select(row) }
    }

    func handleShortcut(_ event: NSEvent) -> Bool {
        guard !isHidden, !scroll.isHidden else { return false }
        let up = DesktopShortcut.up.matches(event)
        if up || DesktopShortcut.down.matches(event) {
            guard !ids.isEmpty, !scroll.isHiddenOrHasHiddenAncestor else { return false }
            let current = selectedID == nil ? (up ? ids.count : -1) : table.selectedRow
            let next = min(ids.count - 1, max(0, current + (up ? -1 : 1)))
            window?.makeFirstResponder(table)
            select(next)
            table.scrollRowToVisible(next)
            return true
        }
        guard !event.isARepeat, let selectedID else { return false }
        return onShortcut?(selectedID, event) == true
    }
}

@MainActor
final class HistoryNavigationWindow: ShortcutWindow {
    weak var historyTable: HistoryTable?
    private var rows: [HistoryRow] = []
    private var selected: HistoryRow?

    func updateRows(from list: NSStackView) {
        let id = selected?.entryID
        rows = list.arrangedSubviews.compactMap { $0 as? HistoryRow }
        select(rows.first { $0.entryID == id })
    }

    private func select(_ row: HistoryRow?) {
        guard row !== selected else { return }
        selected?.isSelected = false
        selected = row
        row?.isSelected = true
    }

    override func handleShortcut(_ event: NSEvent) -> Bool {
        if super.handleShortcut(event) { return true }
        let up = DesktopShortcut.up.matches(event)
        if up || DesktopShortcut.down.matches(event) {
            if let historyTable { return historyTable.handleShortcut(event) }
            guard !rows.isEmpty else { return false }
            let current = rows.firstIndex { $0 === selected } ?? (up ? rows.count : -1)
            let next = min(rows.count - 1, max(0, current + (up ? -1 : 1)))
            let row = rows[next]
            makeFirstResponder(nil)
            select(row)
            row.scrollToVisible(row.bounds)
            return true
        }
        if DesktopShortcut.accept.matches(event), let button = firstResponder as? NSButton,
           button.isEnabled, !button.isHiddenOrHasHiddenAncestor {
            if !event.isARepeat { button.performClick(nil) }
            return true
        }
        guard !event.isARepeat else { return false }
        return historyTable?.handleShortcut(event) ?? (selected?.onShortcut?(event) == true)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            historyTable?.select(at: event.locationInWindow)
            if let row = rows.first(where: { $0.visibleRect.contains($0.convert(event.locationInWindow, from: nil)) }) {
                select(row)
            }
        }
        super.sendEvent(event)
    }

    override func close() {
        super.close()
        kap2RestoreMenuBarModeIfIdle()
    }
}
