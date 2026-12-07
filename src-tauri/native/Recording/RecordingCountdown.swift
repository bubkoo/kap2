import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

@MainActor
final class RecordingCountdown: NSPanel {
    private let number = NSTextField(labelWithString: "")
    private let onCancel: () -> Void

    override var canBecomeKey: Bool { true }

    init(region: CaptureRegion?, onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        let frame = Self.frame(for: region)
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

        let badge = NSView(frame: CGRect(origin: .zero, size: frame.size))
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.83).cgColor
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
        contentView = badge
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

    private static func frame(for region: CaptureRegion?) -> CGRect {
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
        guard let screen else { return CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size) }
        let available = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let area = target?.intersection(available) ?? available
        let anchor = area.isEmpty ? available : area
        let x = min(max(anchor.midX - size / 2, available.minX), available.maxX - size)
        let y = min(max(anchor.midY - size / 2, available.minY), available.maxY - size)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size, height: size)
    }
}
