import AppKit
import ScreenCaptureKit

enum CaptureRegion {
    case display(CGDirectDisplayID, CGRect?)
    case window(CGWindowID)
}

@MainActor
final class RegionPicker: NSObject {
    private enum Mode: Int { case region, window, fullscreen }
    private var windows: [(CGDirectDisplayID, NSWindow, SelectionView)] = []
    private var overlays = [CGDirectDisplayID: SelectionView]()
    private var activeDisplay: CGDirectDisplayID?
    private let candidates: [SCWindow]
    private let complete: (CaptureRegion?) -> Void
    private let modeControl = NSSegmentedControl(labels: ["Area", "Window", "Full Screen"], trackingMode: .selectOne, target: nil, action: nil)
    private let ratios = NSPopUpButton()
    private let windowList = NSPopUpButton()
    private let dimensions = NSTextField(labelWithString: "Drag to select an area")
    private let record = NSButton()
    private var toolbar: NSPanel?
    private weak var toolbarControls: NSStackView?
    private var keyMonitor: Any?
    private var finished = false

    init(candidates: [SCWindow], complete: @escaping (CaptureRegion?) -> Void) {
        self.candidates = candidates
        self.complete = complete
        super.init()
    }

    func show() {
        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let displayID = CGDirectDisplayID(number.uint32Value)
            let window = SelectionWindow(contentRect: screen.frame, styleMask: .borderless,
                                         backing: .buffered, defer: false, screen: screen)
            window.setFrame(screen.frame, display: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.title = "Kap2 Capture Area"
            window.setAccessibilityLabel(window.title)
            window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 2)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isReleasedWhenClosed = false
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.onSelection = { [weak self] in self?.selectDisplay(displayID) }
            view.onCancel = { [weak self] in self?.finish(nil) }
            window.contentView = view
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.group)
            view.setAccessibilityLabel("Drag to select, move or resize the recording area. Press Esc to cancel.")
            window.initialFirstResponder = view
            windows.append((displayID, window, view))
            overlays[displayID] = view
            if screen.frame.contains(mouse) {
                activeDisplay = displayID
                window.makeKeyAndOrderFront(nil)
            } else {
                window.orderFrontRegardless()
            }
        }
        guard let target = windows.first(where: { $0.0 == activeDisplay }) ?? windows.first else {
            finish(nil)
            return
        }
        activeDisplay = target.0
        makeToolbar(on: target.1.screen ?? NSScreen.main)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.finish(nil)
                return nil
            }
            return event
        }
        refresh()
    }

    private var mode: Mode { Mode(rawValue: modeControl.selectedSegment) ?? .region }

    private var ratio: CGFloat? {
        [nil, 16.0 / 9.0, 4.0 / 3.0, 1.0][max(0, ratios.indexOfSelectedItem)]
    }

    private func makeToolbar(on screen: NSScreen?) {
        modeControl.selectedSegment = Mode.region.rawValue
        modeControl.target = self
        modeControl.action = #selector(changeMode)
        ratios.addItems(withTitles: ["Freeform", "16:9", "4:3", "1:1"])
        ratios.target = self
        ratios.action = #selector(changeRatio)
        windowList.target = self
        windowList.action = #selector(changeWindow)
        for window in candidates {
            let app = window.owningApplication?.applicationName ?? "Window"
            let title = window.title.flatMap { $0.isEmpty ? nil : "\(app) · \($0)" } ?? app
            let distinct = windowList.item(withTitle: title) == nil ? title : "\(title) · \(window.windowID)"
            windowList.addItem(withTitle: distinct)
        }
        windowList.selectItem(at: candidates.isEmpty ? -1 : 0)
        windowList.setAccessibilityLabel("Recording Window")
        ratios.setAccessibilityLabel("Aspect Ratio")
        dimensions.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        dimensions.textColor = .secondaryLabelColor
        record.title = "Record"
        record.bezelStyle = .rounded
        record.contentTintColor = NSColor(calibratedRed: 1, green: 0.69, blue: 0.74, alpha: 1)
        record.target = self
        record.action = #selector(startRecording)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelRecording))
        let controls = NSStackView(views: [modeControl, ratios, windowList, dimensions, cancel, record])
        toolbarControls = controls
        controls.alignment = .centerY
        controls.spacing = 10
        controls.translatesAutoresizingMaskIntoConstraints = false

        let panel = SelectionPanel(contentRect: CGRect(x: 0, y: 0, width: 580, height: 58),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        panel.title = "Kap2 Recording Toolbar"
        panel.setAccessibilityLabel(panel.title)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isMovableByWindowBackground = true
        let bubble = NSView()
        bubble.wantsLayer = true
        bubble.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 0.98).cgColor
        bubble.layer?.cornerRadius = 24
        bubble.layer?.borderWidth = 1
        bubble.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        bubble.addSubview(controls)
        panel.contentView = bubble
        NSLayoutConstraint.activate([
            controls.centerXAnchor.constraint(equalTo: bubble.centerXAnchor),
            controls.centerYAnchor.constraint(equalTo: bubble.centerYAnchor),
            controls.leadingAnchor.constraint(greaterThanOrEqualTo: bubble.leadingAnchor, constant: 14),
            controls.trailingAnchor.constraint(lessThanOrEqualTo: bubble.trailingAnchor, constant: -14),
            windowList.widthAnchor.constraint(lessThanOrEqualToConstant: 192)
        ])
        if let screen {
            panel.setFrameOrigin(CGPoint(x: screen.visibleFrame.midX - panel.frame.width / 2,
                                         y: screen.visibleFrame.minY + 35))
        }
        toolbar = panel
        panel.initialFirstResponder = modeControl
        panel.makeKeyAndOrderFront(nil)
    }

    private func selectDisplay(_ id: CGDirectDisplayID) {
        guard mode != .window else { return }
        activeDisplay = id
        refresh()
    }

    @objc private func changeMode() { refresh() }

    @objc private func changeRatio() {
        if let activeDisplay { overlays[activeDisplay]?.applyRatio(ratio) }
        refresh()
    }

    @objc private func changeWindow() { refresh() }

    private var selectedWindow: SCWindow? {
        let index = windowList.indexOfSelectedItem
        return candidates.indices.contains(index) ? candidates[index] : nil
    }

    private func refresh() {
        ratios.isHidden = mode != .region
        windowList.isHidden = mode != .window
        for (id, _, view) in windows {
            view.ratio = ratio
            view.allowsRegionEditing = mode == .region
            switch mode {
            case .region: view.highlight = id == activeDisplay ? nil : .zero
            case .fullscreen: view.highlight = id == activeDisplay ? view.bounds : .zero
            case .window:
                let display = CGDisplayBounds(id)
                if let frame = selectedWindow?.frame {
                    let intersection = frame.intersection(display)
                    view.highlight = intersection.isNull ? .zero : intersection.offsetBy(dx: -display.minX, dy: -display.minY)
                } else {
                    view.highlight = .zero
                }
            }
            view.needsDisplay = true
        }

        let view = activeDisplay.flatMap { overlays[$0] }
        let selected = mode == .region ? view?.selection.size : view?.bounds.size
        if mode == .window {
            record.isEnabled = selectedWindow != nil
            dimensions.stringValue = selectedWindow == nil ? "No windows available" : "Record selected window"
        } else if let selected, selected.width >= 4, selected.height >= 4 {
            let scale = view?.window?.backingScaleFactor ?? 1
            dimensions.stringValue = "\(Int(selected.width * scale) / 2 * 2) × \(Int(selected.height * scale) / 2 * 2) px"
            record.isEnabled = true
        } else {
            dimensions.stringValue = "Drag to select an area"
            record.isEnabled = false
        }
        if let toolbar, let controls = toolbarControls {
            let available = toolbar.screen?.visibleFrame ?? toolbar.frame
            let width = min(available.width - 24, max(580, ceil(controls.fittingSize.width) + 28))
            var frame = toolbar.frame
            frame.origin.x = min(max(available.minX + 12, frame.midX - width / 2), available.maxX - width - 12)
            frame.size.width = width
            toolbar.setFrame(frame, display: true)
        }
    }

    @objc private func startRecording() {
        switch mode {
        case .region:
            guard let id = activeDisplay, let view = overlays[id],
                  view.selection.width >= 4, view.selection.height >= 4 else { return }
            finish(.display(id, view.selection))
        case .window:
            if let selectedWindow { finish(.window(selectedWindow.windowID)) }
        case .fullscreen:
            if let activeDisplay { finish(.display(activeDisplay, nil)) }
        }
    }

    @objc private func cancelRecording() { finish(nil) }

    func finish(_ selection: CaptureRegion?) {
        guard !finished else { return }
        finished = true
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        toolbar?.close()
        toolbar = nil
        for (_, window, _) in windows { window.close() }
        windows.removeAll()
        overlays.removeAll()
        complete(selection)
    }
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class SelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

private final class SelectionView: NSView {
    var onSelection: (() -> Void)?
    var onCancel: (() -> Void)?
    var ratio: CGFloat?
    var allowsRegionEditing = true
    var highlight: CGRect?
    private(set) var selection = CGRect.zero
    private var drag: Drag?
    private struct Drag {
        let anchor: CGPoint
        let original: CGRect
        let resize: Bool
    }
    private var corners: [CGPoint] {
        [CGPoint(x: selection.minX, y: selection.minY), CGPoint(x: selection.maxX, y: selection.minY),
         CGPoint(x: selection.minX, y: selection.maxY), CGPoint(x: selection.maxX, y: selection.maxY)]
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onSelection?()
        guard allowsRegionEditing else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !selection.isEmpty,
           let corner = corners.firstIndex(where: { abs($0.x - point.x) < 10 && abs($0.y - point.y) < 10 }) {
            drag = Drag(anchor: corners[3 - corner], original: selection, resize: true)
        } else if selection.contains(point) {
            drag = Drag(anchor: point, original: selection, resize: false)
        } else {
            drag = Drag(anchor: point, original: .zero, resize: true)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let point = convert(event.locationInWindow, from: nil)
        if drag.resize {
            let end = CGPoint(x: min(max(0, point.x), bounds.maxX), y: min(max(0, point.y), bounds.maxY))
            let dx = end.x - drag.anchor.x
            let dy = end.y - drag.anchor.y
            var width = abs(dx)
            var height = abs(dy)
            if let ratio {
                width = min(width, height * ratio)
                height = width / ratio
            }
            selection = CGRect(x: drag.anchor.x - (dx < 0 ? width : 0), y: drag.anchor.y - (dy < 0 ? height : 0),
                               width: width, height: height)
        } else {
            selection.origin.x = min(max(0, drag.original.minX + point.x - drag.anchor.x), bounds.width - selection.width)
            selection.origin.y = min(max(0, drag.original.minY + point.y - drag.anchor.y), bounds.height - selection.height)
        }
        onSelection?()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        if !drag.original.isEmpty || drag.resize {
            mouseDragged(with: event)
        }
        if selection.width < 4 || selection.height < 4 { selection = drag.original }
        self.drag = nil
        onSelection?()
        needsDisplay = true
    }

    func applyRatio(_ ratio: CGFloat?) {
        guard let ratio, !selection.isEmpty else { return }
        let width = min(selection.width, selection.height * ratio)
        selection.size = CGSize(width: width, height: width / ratio)
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    override func draw(_ dirtyRect: NSRect) {
        let shown = highlight ?? selection
        let shading = NSBezierPath(rect: bounds)
        if !shown.isEmpty { shading.appendRect(shown) }
        shading.windingRule = .evenOdd
        NSColor(calibratedWhite: 0.035, alpha: 0.55).setFill()
        shading.fill()

        if shown.isEmpty {
            if allowsRegionEditing && highlight == nil {
                drawPill("Select an area, then click Record    ·    Esc to cancel", centerX: bounds.midX, top: 44)
            }
        } else {
            let outline = shown.insetBy(dx: 0.5, dy: 0.5)
            guard outline.width > 0, outline.height > 0 else { return }
            let radius = min(8, outline.width / 2, outline.height / 2)
            let border = NSBezierPath(roundedRect: outline, xRadius: radius, yRadius: radius)
            NSColor.white.withAlphaComponent(0.9).setStroke()
            border.lineWidth = 1
            border.stroke()

            if allowsRegionEditing {
                NSColor(calibratedRed: 0.87, green: 0.81, blue: 1, alpha: 1).setFill()
                for point in corners {
                    NSBezierPath(ovalIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)).fill()
                }
            }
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
