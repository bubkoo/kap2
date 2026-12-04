import AppKit

@_cdecl("kap2_configure_preferences_titlebar")
@MainActor
func kap2ConfigurePreferencesTitlebar(_ pointer: UnsafeMutableRawPointer) {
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

    window.contentMinSize = minimumContentSize
    window.contentMaxSize = maximumContentSize
    window.setFrame(frame, display: false)
    PreferencesWindowHeight.shared.attach(to: window)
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
func setCenteredWindowTitle(_ title: String, on window: NSWindow) {
    window.title = title
    if let toolbar = window.toolbar as? CenteredTitleToolbar {
        toolbar.label.stringValue = title
    } else {
        window.titleVisibility = .hidden
        window.toolbarStyle = .unifiedCompact
        window.toolbar = CenteredTitleToolbar(title)
    }
}

@MainActor
func makeHistoryWindow(_ title: String) -> HistoryNavigationWindow {
    let window = HistoryNavigationWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 560),
        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    setCenteredWindowTitle(title, on: window)
    window.minSize = NSSize(width: 600, height: 400)
    window.backgroundColor = .windowBackgroundColor
    window.isReleasedWhenClosed = false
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
    let label: NSTextField

    init(_ title: String) {
        label = NSTextField(labelWithString: title)
        super.init(identifier: NSToolbar.Identifier("CenteredWindowTitle"))
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 340).isActive = true
        label.setAccessibilityElement(false)
        delegate = self
        centeredItemIdentifiers = [Self.titleID]
    }

    required init?(coder: NSCoder) { nil }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.titleID] }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.titleID] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.titleID else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.view = label
        item.visibilityPriority = .high
        return item
    }
}
