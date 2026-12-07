import AppKit

@MainActor
final class ExportResultWindow: NSWindowController, NSWindowDelegate {
    private static var openWindows: [UUID: ExportResultWindow] = [:]
    private let id: UUID
    private let result = ExportResultView(frame: .zero)
    private var closed = false

    init(id: UUID, filename: String, format: VideoExport, size: CGSize, sourceWindow: NSWindow?) {
        self.id = id
        let window = ShortcutWindow(contentRect: CGRect(origin: .zero, size: CGSize(width: 600, height: 320)),
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.backgroundColor = .windowBackgroundColor
        setCenteredWindowTitle(filename, on: window)
        window.onShortcut = { [weak result] event in result?.handleShortcut(event) == true }
        let root = NSView()
        let inset: CGFloat = 16
        result.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(result)
        window.contentView = root
        NSLayoutConstraint.activate([
            result.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            result.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            result.topAnchor.constraint(equalTo: root.topAnchor, constant: inset),
            result.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -inset)
        ])
        result.begin(format: format, size: size, filename: filename)
        if let screen = sourceWindow?.screen ?? NSScreen.main {
            let available = screen.visibleFrame.insetBy(dx: 20, dy: 16)
            let chromeHeight = window.frame.height - window.contentLayoutRect.height
            let padding = CGSize(width: 2 * inset, height: 2 * inset + chromeHeight)
            let fitted = result.preferredWindowSize(in: available.size, at: screen.backingScaleFactor, insets: padding)
            window.minSize = CGSize(width: min(fitted.width, ExportResultView.minimumSize.width + padding.width),
                                    height: min(fitted.height, ExportResultView.minimumSize.height + padding.height))
            let anchor = sourceWindow?.frame ?? available
            let offset = CGFloat(Self.openWindows.count % 5) * 22
            let x = min(max(anchor.midX - fitted.width / 2 + offset, available.minX), available.maxX - fitted.width)
            let y = min(max(anchor.midY - fitted.height / 2 - offset, available.minY), available.maxY - fitted.height)
            window.setFrame(CGRect(x: x.rounded(), y: y.rounded(), width: fitted.width, height: fitted.height), display: false)
        } else {
            window.center()
        }
    }

    required init?(coder: NSCoder) { nil }

    func present(back: @escaping () -> Void, cancel: @escaping () -> Void, retry: @escaping () -> Void) {
        result.onBack = back
        result.onCancel = cancel
        result.onRetry = retry
        Self.openWindows[id] = self
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
    }

    func updateProgress(_ message: String, fraction: Double?) {
        if !closed { result.updateProgress(message, fraction: fraction) }
    }

    func show(_ url: URL, format: VideoExport, status: String?) {
        guard !closed else { return }
        if let window, window.title != url.lastPathComponent { setCenteredWindowTitle(url.lastPathComponent, on: window) }
        result.show(url, format: format, status: status)
    }

    func fail(_ message: String) {
        if !closed { result.fail(message) }
    }

    func windowDidResignKey(_ notification: Notification) { result.pause() }

    func windowWillClose(_ notification: Notification) {
        closed = true
        result.clearPreview()
        Self.openWindows.removeValue(forKey: id)
        kap2RestoreMenuBarModeIfIdle()
    }
}
