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
