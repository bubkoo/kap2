import AppKit

extension NSView {
    // AppKit can report a visible drawing area larger than the view's hit area.
    var cursorHitRect: NSRect { bounds.intersection(visibleRect) }
}

@MainActor
class Kap2ActionButton: NSButton {
    override var isEnabled: Bool {
        didSet {
            if oldValue != isEnabled { window?.invalidateCursorRects(for: self) }
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let rect = cursorHitRect
        if !rect.isEmpty { addCursorRect(rect, cursor: isEnabled ? .pointingHand : .arrow) }
    }
}

@MainActor
final class Kap2ActionPopUpButton: NSPopUpButton {
    override var isEnabled: Bool {
        didSet {
            if oldValue != isEnabled { window?.invalidateCursorRects(for: self) }
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let rect = cursorHitRect
        if !rect.isEmpty { addCursorRect(rect, cursor: isEnabled ? .pointingHand : .arrow) }
    }
}

@MainActor
final class Kap2FloatingActionButton: Kap2ActionButton {
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = nil
        let rect = cursorHitRect
        guard !rect.isEmpty else { return }
        let area = NSTrackingArea(rect: rect, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        guard cursorHitRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        let cursor: NSCursor = isEnabled ? .pointingHand : .arrow
        cursor.set()
    }
}
