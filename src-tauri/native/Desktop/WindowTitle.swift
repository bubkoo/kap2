import AppKit

@_cdecl("kap2_configure_preferences_titlebar")
@MainActor
func kap2ConfigurePreferencesTitlebar(_ pointer: UnsafeMutableRawPointer,
                                      _ onSectionChange: @escaping @convention(c) (UnsafePointer<CChar>) -> Void) {
    let window = Unmanaged<NSWindow>.fromOpaque(pointer).takeUnretainedValue()
    window.title = L10n.text("preferences.title")
    let frame = window.frame
    let minimumContentSize = window.contentMinSize
    let maximumContentSize = window.contentMaxSize

    // AppKit expands the height limits when it adds a toolbar.
    window.contentMinSize.height = 0
    window.contentMaxSize.height = .greatestFiniteMagnitude
    window.toolbarStyle = .unified
    window.toolbar = NSToolbar(identifier: "PreferencesTitlebar")
    window.titlebarSeparatorStyle = .none
    if #available(macOS 26.0, *) {
        installPreferencesSidebar(in: window, onSectionChange: onSectionChange)
    }

    window.contentMinSize = minimumContentSize
    window.contentMaxSize = maximumContentSize
    window.setFrame(frame, display: false)
    PreferencesWindowHeight.shared.attach(to: window)
}

@available(macOS 26.0, *)
@MainActor
func configureSidebarWindow(_ window: NSWindow) {
    window.styleMask.insert(.fullSizeContentView)
    window.titlebarAppearsTransparent = true
    // A compact toolbar leaves the traffic lights above the glass pane.
    window.toolbarStyle = .unified
    // AppKit draws the window outline and the floating sidebar's active shadow.
    window.backgroundColor = .windowBackgroundColor
    window.isOpaque = true
}

@_cdecl("kap2_resize_preferences")
@MainActor
func kap2ResizePreferences(_ contentHeight: Double) {
    PreferencesWindowHeight.shared.update(contentHeight)
}

@MainActor
private final class PreferencesWindowHeight: NSObject {
    static let shared = PreferencesWindowHeight()
    private weak var window: NSWindow?
    private var contentHeight: CGFloat?

    func attach(to window: NSWindow) {
        self.window = window
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(displayChanged(_:)),
                           name: NSWindow.didChangeScreenNotification, object: window)
        center.addObserver(self, selector: #selector(displayChanged(_:)),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func update(_ height: CGFloat) {
        contentHeight = height
        fit()
    }

    @objc private func displayChanged(_ notification: Notification) { fit() }

    private func fit() {
        guard let window, let contentHeight, let content = window.contentView,
              let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame.insetBy(dx: 0, dy: 16)
        let current = window.frame
        // The overlay title bar is already part of the webview's measurement.
        let chrome = current.height - content.bounds.height
        let height = min(ceil(contentHeight + chrome), floor(visible.height))
        let top = min(max(current.maxY, visible.minY + height), visible.maxY)
        let fittedContentHeight = height - chrome

        if window.contentMinSize.height != fittedContentHeight || window.contentMaxSize.height != fittedContentHeight {
            // Clear the previous cap before locking the new height.
            window.contentMaxSize.height = .greatestFiniteMagnitude
            window.contentMinSize.height = fittedContentHeight
            window.contentMaxSize.height = fittedContentHeight
        }
        let frame = NSRect(x: current.minX, y: top - height, width: current.width, height: height)
        if frame != current { window.setFrame(frame, display: window.isVisible) }
    }
}

@MainActor
func setCenteredWindowTitle(_ title: String, on window: NSWindow,
                            sidebarItem: NSToolbarItem? = nil, trailingItem: NSToolbarItem? = nil,
                            maximumTitleWidth: CGFloat = 340) {
    window.title = title
    let hasActions = sidebarItem != nil || trailingItem != nil
    if let toolbar = window.toolbar as? CenteredTitleToolbar, !hasActions {
        toolbar.label.stringValue = title
    } else {
        window.titleVisibility = .hidden
        window.toolbarStyle = .unifiedCompact
        window.toolbar = CenteredTitleToolbar(title, sidebarItem: sidebarItem, trailingItem: trailingItem,
                                              maximumTitleWidth: maximumTitleWidth)
        if hasActions { window.titlebarSeparatorStyle = .none }
    }
}

@MainActor
func makeHistoryWindow(_ title: String, contentSize: NSSize? = nil,
                       sidebarItem: NSToolbarItem? = nil, trailingItem: NSToolbarItem? = nil) -> HistoryNavigationWindow {
    let size = contentSize ?? NSSize(width: 720, height: 560)
    let window = HistoryNavigationWindow(contentRect: CGRect(origin: .zero, size: size),
        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    setCenteredWindowTitle(title, on: window, sidebarItem: sidebarItem, trailingItem: trailingItem)
    window.minSize = NSSize(width: 600, height: 400)
    window.backgroundColor = .windowBackgroundColor
    window.isReleasedWhenClosed = false
    if let contentSize {
        window.setContentSize(contentSize)
        if let available = NSScreen.main?.visibleFrame {
            var frame = window.frame
            frame.size.width = min(frame.width, available.width)
            frame.size.height = min(frame.height, available.height)
            if frame != window.frame { window.setFrame(frame, display: false) }
        }
    }
    window.center()
    return window
}

@MainActor
final class HistoryDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private let historyDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = .autoupdatingCurrent
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter
}()

@MainActor
func historyTimestamp(_ date: Date) -> String {
    historyDateFormatter.string(from: date)
}

@MainActor
private final class CenteredTitleToolbar: NSToolbar, NSToolbarDelegate {
    private static let titleID = NSToolbarItem.Identifier("WindowTitle")
    private let sidebarItem: NSToolbarItem?
    private let trailingItem: NSToolbarItem?
    let label: NSTextField

    init(_ title: String, sidebarItem: NSToolbarItem?, trailingItem: NSToolbarItem?, maximumTitleWidth: CGFloat) {
        self.sidebarItem = sidebarItem
        self.trailingItem = trailingItem
        label = NSTextField(labelWithString: title)
        super.init(identifier: NSToolbar.Identifier("CenteredWindowTitle"))
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.widthAnchor.constraint(lessThanOrEqualToConstant: maximumTitleWidth).isActive = true
        label.setAccessibilityElement(false)
        delegate = self
        centeredItemIdentifiers = [Self.titleID]
    }

    required init?(coder: NSCoder) { nil }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let leading = sidebarItem.map { item -> [NSToolbarItem.Identifier] in
            if #available(macOS 26.0, *) {
                // Keep the toggle in the sidebar section of the system toolbar.
                return [item.itemIdentifier, .sidebarTrackingSeparator, .flexibleSpace]
            }
            return [item.itemIdentifier, .flexibleSpace]
        } ?? []
        let trailing = trailingItem.map { [NSToolbarItem.Identifier.flexibleSpace, $0.itemIdentifier] } ?? []
        return leading + [Self.titleID] + trailing
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.titleID else {
            return [sidebarItem, trailingItem].compactMap { $0 }.first { $0.itemIdentifier == identifier }
        }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.view = label
        item.visibilityPriority = .high
        return item
    }
}
