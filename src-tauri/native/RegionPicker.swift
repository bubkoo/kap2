import AppKit

struct CaptureRegion {
    let displayID: CGDirectDisplayID
    let rect: CGRect
}

@MainActor
final class RegionPicker {
    private var windows: [NSWindow] = []
    private let complete: (CaptureRegion?) -> Void

    init(complete: @escaping (CaptureRegion?) -> Void) {
        self.complete = complete
    }

    func show() {
        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                continue
            }
            let displayID = CGDirectDisplayID(number.uint32Value)
            let window = SelectionWindow(contentRect: screen.frame, styleMask: .borderless,
                                         backing: .buffered, defer: false, screen: screen)
            window.setFrame(screen.frame, display: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.title = "Kap2 框选录制区域"
            window.setAccessibilityLabel(window.title)
            // Keep the menu bar available so it can also cancel selection.
            window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isReleasedWhenClosed = false
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.onSelection = { [weak self] rect in
                self?.finish(rect.map { CaptureRegion(displayID: displayID, rect: $0) })
            }
            window.contentView = view
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.group)
            view.setAccessibilityLabel("拖动选择录制区域，按 Esc 取消")
            window.initialFirstResponder = view
            windows.append(window)
            if screen.frame.contains(mouse) {
                window.makeKeyAndOrderFront(nil)
            } else {
                window.orderFrontRegardless()
            }
        }
        if windows.isEmpty { finish(nil) }
    }

    func finish(_ selection: CaptureRegion?) {
        for window in windows { window.close() }
        windows.removeAll()
        complete(selection)
    }
}

private final class SelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

private final class SelectionView: NSView {
    var onSelection: ((CGRect?) -> Void)?
    private var origin: CGPoint?
    private var selection = CGRect.zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        origin = convert(event.locationInWindow, from: nil)
        selection = .zero
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: min(origin.x, point.x), y: min(origin.y, point.y),
                           width: abs(point.x - origin.x), height: abs(point.y - origin.y))
            .intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        origin = nil
        if selection.width >= 4 && selection.height >= 4 {
            onSelection?(selection)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onSelection?(nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shading = NSBezierPath(rect: bounds)
        if !selection.isEmpty { shading.appendRect(selection) }
        shading.windingRule = .evenOdd
        NSColor(calibratedWhite: 0.035, alpha: 0.55).setFill()
        shading.fill()

        if selection.isEmpty {
            drawPill("拖动选择录制区域    ·    Esc 取消", centerX: bounds.midX, top: 44)
        } else {
            let outline = selection.insetBy(dx: 0.5, dy: 0.5)
            guard outline.width > 0, outline.height > 0 else { return }
            let radius = min(8, outline.width / 2, outline.height / 2)
            let border = NSBezierPath(roundedRect: outline, xRadius: radius, yRadius: radius)
            NSColor.white.withAlphaComponent(0.9).setStroke()
            border.lineWidth = 1
            border.stroke()

            let scale = window?.backingScaleFactor ?? 1
            let width = Int((selection.width * scale).rounded(.down)) / 2 * 2
            let height = Int((selection.height * scale).rounded(.down)) / 2 * 2
            let top = selection.maxY + 42 <= bounds.maxY ? selection.maxY + 8 : selection.minY - 42
            drawPill("\(width) × \(height) px", centerX: selection.midX, top: max(8, top))
        }
    }

    private func drawPill(_ text: String, centerX: CGFloat, top: CGFloat) {
        let label = NSAttributedString(string: text, attributes: [
            .foregroundColor: NSColor(calibratedWhite: 0.95, alpha: 1),
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        ])
        let size = label.size()
        let width = size.width + 32
        let height = size.height + 18
        let x = max(8, min(centerX - width / 2, bounds.maxX - width - 8))
        let frame = CGRect(x: x, y: top, width: width, height: height)
        let pill = NSBezierPath(roundedRect: frame, xRadius: height / 2, yRadius: height / 2)
        NSColor(calibratedWhite: 0.10, alpha: 0.94).setFill()
        pill.fill()
        NSColor.white.withAlphaComponent(0.16).setStroke()
        pill.lineWidth = 1
        pill.stroke()
        label.draw(at: CGPoint(x: frame.minX + 16, y: frame.minY + 9))
    }
}
