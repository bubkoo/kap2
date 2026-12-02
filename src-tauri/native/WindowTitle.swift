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
func makeHistoryWindow(_ title: String) -> NSWindow {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 560),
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
