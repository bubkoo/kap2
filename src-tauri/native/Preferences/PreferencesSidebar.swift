import AppKit

@available(macOS 26.0, *)
@MainActor
func installPreferencesSidebar(in window: NSWindow,
                               onSectionChange: @escaping @convention(c) (UnsafePointer<CChar>) -> Void) {
    guard let webContent = window.contentView else { return }
    let root = NSView(frame: webContent.frame)
    configureSidebarWindow(window)

    let sidebar = PreferencesSidebar(onSectionChange: onSectionChange)
    let navigation = NSSplitViewItem(sidebarWithViewController: sidebar)
    navigation.minimumThickness = 122
    navigation.maximumThickness = 196
    navigation.holdingPriority = .defaultLow + 1
    navigation.canCollapse = false

    // Tao reads the window's content view during layout, so keep one attached while moving WebKit.
    window.contentView = root
    let content = NSViewController()
    let detailHost = NSView()
    content.view = detailHost
    detailHost.addSubview(webContent)
    webContent.translatesAutoresizingMaskIntoConstraints = false
    // The web content lays out its own title row and uses the split view's horizontal safe area.
    NSLayoutConstraint.activate([
        webContent.leadingAnchor.constraint(equalTo: detailHost.safeAreaLayoutGuide.leadingAnchor),
        webContent.trailingAnchor.constraint(equalTo: detailHost.trailingAnchor),
        webContent.topAnchor.constraint(equalTo: detailHost.topAnchor),
        webContent.bottomAnchor.constraint(equalTo: detailHost.bottomAnchor)
    ])
    let detail = NSSplitViewItem(viewController: content)
    detail.minimumThickness = 332
    detail.automaticallyAdjustsSafeAreaInsets = true

    let split = NSSplitViewController()
    split.splitView.isVertical = true
    split.splitView.dividerStyle = .thin
    split.addSplitViewItem(navigation)
    split.addSplitViewItem(detail)

    let controller = NSViewController()
    controller.view = root
    controller.addChild(split)
    split.view.frame = root.bounds
    split.view.autoresizingMask = [.width, .height]
    root.addSubview(split.view)
    window.contentViewController = controller
    window.initialFirstResponder = sidebar.table
}

@_cdecl("kap2_select_plugin_preferences_section")
@MainActor
func kap2SelectPluginPreferencesSection(_ pointer: UnsafeMutableRawPointer) {
    guard #available(macOS 26.0, *) else { return }
    let window = Unmanaged<NSWindow>.fromOpaque(pointer).takeUnretainedValue()
    let split = window.contentViewController?.children.first as? NSSplitViewController
    let sidebar = split?.splitViewItems.first?.viewController as? PreferencesSidebar
    sidebar?.select(.plugins)
}

@available(macOS 26.0, *)
@MainActor
private final class PreferencesSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    enum Section: String, CaseIterable {
        case general, recording, export, plugins

        var title: String {
            switch self {
            case .general: L10n.text("preferences.general")
            case .recording: L10n.text("preferences.recording")
            case .export: L10n.text("preferences.export")
            case .plugins: L10n.text("preferences.plugins")
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .recording: "record.circle"
            case .export: "square.and.arrow.up"
            case .plugins: "puzzlepiece.extension"
            }
        }
    }

    let table = PreferencesSectionTable()
    private let sections = Section.allCases
    private let onSectionChange: @convention(c) (UnsafePointer<CChar>) -> Void

    init(onSectionChange: @escaping @convention(c) (UnsafePointer<CChar>) -> Void) {
        self.onSectionChange = onSectionChange
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 196, height: 0))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("PreferenceSection"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.backgroundColor = .clear
        table.rowHeight = 34
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.allowsEmptySelection = false
        table.dataSource = self
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        table.delegate = self
        table.setAccessibilityLabel(L10n.text("preferences.sections"))

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.verticalScroller?.controlSize = .small
        scroll.documentView = table
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // Align the first navigation row with the top of the web preferences panels.
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        publishSelection()
    }

    func select(_ section: Section) {
        guard let row = sections.firstIndex(of: section) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { sections.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        publishSelection()
    }

    private func publishSelection() {
        let row = table.selectedRow
        guard sections.indices.contains(row) else { return }
        sections[row].rawValue.withCString(onSectionChange)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let section = sections[row]
        let cell = NSTableCellView()
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: section.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        icon.setAccessibilityElement(false)
        let label = NSTextField(labelWithString: section.title)
        label.lineBreakMode = .byTruncatingTail
        cell.textField = label
        cell.imageView = icon
        for view in [icon, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}

@MainActor
private final class PreferencesSectionTable: NSTableView {
    override func keyDown(with event: NSEvent) {
        guard numberOfRows > 0 else {
            super.keyDown(with: event)
            return
        }
        let row: Int
        switch true {
        case DesktopShortcut.up.matches(event), DesktopShortcut.left.matches(event):
            row = (max(0, selectedRow) + numberOfRows - 1) % numberOfRows
        case DesktopShortcut.down.matches(event), DesktopShortcut.right.matches(event):
            row = (selectedRow + 1) % numberOfRows
        case DesktopShortcut.home.matches(event): row = 0
        case DesktopShortcut.end.matches(event): row = numberOfRows - 1
        default:
            super.keyDown(with: event)
            return
        }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        scrollRowToVisible(row)
    }
}
