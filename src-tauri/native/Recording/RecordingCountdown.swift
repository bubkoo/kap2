import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

@MainActor
final class RecordingCountdown: NSPanel {
    private static let surfaceColor = NSColor.black.withAlphaComponent(0.83).cgColor
    private let number = NSTextField(labelWithString: "")
    private let onCancel: () -> Void

    override var canBecomeKey: Bool { true }

    init(region: CaptureRegion?, pauseShortcut: RecordingShortcut?, stopShortcut: RecordingShortcut?,
         onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        let shortcuts = Self.shortcutStrip(pause: pauseShortcut, stop: stopShortcut)
        let layout = Self.frames(for: region, shortcutSize: shortcuts?.fittingSize)
        let frame = layout.shortcuts.map { layout.badge.union($0) } ?? layout.badge
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = L10n.text("recording.countdown")
        setAccessibilityLabel(title)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let content = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let badge = NSView(frame: layout.badge.offsetBy(dx: -frame.minX, dy: -frame.minY))
        badge.wantsLayer = true
        badge.layer?.backgroundColor = Self.surfaceColor
        badge.layer?.cornerRadius = 26
        number.font = .monospacedDigitSystemFont(ofSize: 44, weight: .semibold)
        number.textColor = .white
        number.alignment = .center
        number.setAccessibilityHelp(L10n.text("recording.countdown.esc"))
        number.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(number)
        NSLayoutConstraint.activate([
            number.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            number.centerYAnchor.constraint(equalTo: badge.centerYAnchor)
        ])
        content.addSubview(badge)
        if let shortcuts, let shortcutFrame = layout.shortcuts {
            shortcuts.frame = shortcutFrame.offsetBy(dx: -frame.minX, dy: -frame.minY)
            content.addSubview(shortcuts)
        }
        contentView = content
    }

    func wait(onLastSecond: ((TimeInterval) -> Void)? = nil) async -> Bool {
        guard !Task.isCancelled else { return false }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(cancel),
                              name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        defer {
            workspace.removeObserver(self)
            orderOut(nil)
        }
        showNumber(3)
        makeKeyAndOrderFront(nil)
        let started = ContinuousClock.now
        let deadline = started.advanced(by: .seconds(3))
        do {
            for elapsed in 1...3 {
                try await Task.sleep(until: started.advanced(by: .seconds(elapsed)))
                if elapsed < 3 { showNumber(3 - elapsed) }
                if elapsed == 2, let onLastSecond {
                    let timeLeft = ContinuousClock.now.duration(to: deadline).components
                    onLastSecond(max(0, Double(timeLeft.seconds) + Double(timeLeft.attoseconds) / 1e18))
                }
            }
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == kVK_Escape,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if !event.isARepeat { cancel() }
            return
        }
        super.sendEvent(event)
    }

    @objc private func cancel() { onCancel() }

    private func showNumber(_ remaining: Int) {
        number.stringValue = String(remaining)
        number.setAccessibilityLabel(remaining == 1 ? L10n.text("recording.countdown.one") : L10n.text("recording.countdown.remaining", ["remaining": String(remaining)]))
    }

    private static func shortcutStrip(pause: RecordingShortcut?, stop: RecordingShortcut?) -> NSStackView? {
        let pauseHint = pause.map { shortcutHint(L10n.text("recording.countdown.pauseResume"), shortcut: $0) }
        let stopHint = stop.map { shortcutHint(L10n.text("recording.stop"), shortcut: $0) }
        let rows = [pauseHint, stopHint].compactMap { $0 }
        guard !rows.isEmpty else { return nil }

        let grid = NSGridView(views: rows)
        grid.columnSpacing = 6
        grid.rowSpacing = 4
        grid.yPlacement = .center
        grid.column(at: 0).xPlacement = .fill
        grid.column(at: 1).xPlacement = .leading

        let strip = NSStackView(views: [grid])
        strip.edgeInsets = NSEdgeInsets(top: 6, left: 9, bottom: 6, right: 9)
        strip.wantsLayer = true
        strip.layer?.backgroundColor = surfaceColor
        strip.layer?.cornerRadius = 9
        return strip
    }

    private static func shortcutHint(_ title: String, shortcut: RecordingShortcut) -> [NSView] {
        let display = DesktopShortcut(shortcut.menuKey, shortcut.menuModifiers).display
        let keys = NSTextField(labelWithString: display)
        keys.font = .systemFont(ofSize: 12, weight: .medium)
        keys.textColor = .white
        keys.alignment = .center
        keys.setAccessibilityElement(false)

        let keycap = NSStackView(views: [keys])
        keycap.edgeInsets = NSEdgeInsets(top: 2, left: 5, bottom: 2, right: 5)
        keycap.wantsLayer = true
        keycap.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.13).cgColor
        keycap.layer?.cornerRadius = 5

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .white.withAlphaComponent(0.85)
        label.setAccessibilityLabel("\(title) \(display)")

        return [keycap, label]
    }

    private static func frames(for region: CaptureRegion?, shortcutSize: CGSize?) -> (badge: CGRect, shortcuts: CGRect?) {
        let displayBounds: CGRect? = switch region {
        case let .display(id, area):
            area.map { $0.offsetBy(dx: CGDisplayBounds(id).minX, dy: CGDisplayBounds(id).minY) } ?? CGDisplayBounds(id)
        case let .window(window): window.frame
        case nil: nil
        }
        let screens = NSScreen.screens
        let target = displayBounds.flatMap { bounds in
            screens.first.map { CGRect(x: bounds.minX, y: $0.frame.maxY - bounds.maxY,
                                       width: bounds.width, height: bounds.height) }
        }
        let mouse = NSEvent.mouseLocation
        let center = target.map { CGPoint(x: $0.midX, y: $0.midY) } ?? mouse
        let screen = screens.first { $0.frame.contains(center) }
            ?? screens.first { screen in target?.intersects(screen.frame) == true }
            ?? NSScreen.main
        let size: CGFloat = 88
        let available = screen?.visibleFrame.insetBy(dx: 8, dy: 8)
        let badge: CGRect
        if let available {
            let area = target?.intersection(available) ?? available
            let anchor = area.isEmpty ? available : area
            let x = min(max(anchor.midX - size / 2, available.minX), available.maxX - size)
            let y = min(max(anchor.midY - size / 2, available.minY), available.maxY - size)
            badge = CGRect(x: x.rounded(), y: y.rounded(), width: size, height: size)
        } else {
            badge = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
        }
        guard let shortcutSize else { return (badge, nil) }

        let gap: CGFloat = 8
        let width = ceil(shortcutSize.width)
        let height = ceil(shortcutSize.height)
        var x = badge.midX - width / 2
        var y = badge.minY - gap - height
        if let available {
            x = min(max(x, available.minX), available.maxX - width)
            if y < available.minY { y = badge.maxY + gap }
        }
        return (badge, CGRect(x: x.rounded(), y: y, width: width, height: height))
    }
}
