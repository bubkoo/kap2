import AppKit
import AVFoundation

@MainActor
final class EditorTimeline: NSView {
    private static let rulerHeight: CGFloat = 23
    private static let lowerInset: CGFloat = 10
    private static let trimHandleWidth: CGFloat = 10
    private static let trimHandleHitWidth: CGFloat = 12
    private static let trimColor = NSColor(srgbRed: 15.0 / 255, green: 126.0 / 255, blue: 1, alpha: 1)
    static let preferredHeight = rulerHeight + 40 + lowerInset

    private enum PointerTarget {
        case trim(TimelineHandle)
        case range
        case seek(onPlayhead: Bool)

        @MainActor var cursor: NSCursor {
            switch self {
            case .trim: .columnResize
            case .range, .seek(onPlayhead: true): .openHand
            case .seek(onPlayhead: false): .pointingHand
            }
        }
    }

    private enum DragTarget {
        case handle(TimelineHandle, grabOffset: CGFloat)
        case range(anchor: Double)
    }

    private struct Drag {
        let target: DragTarget
        let original: TimelineSelection
        var point: CGFloat
    }

    enum Interaction {
        case began
        case ended(preservingPlayhead: Bool)
        case seekCompleted
        case trimCompleted
    }

    var onEdit: ((_ rangeChanged: Bool, _ playheadMoved: Bool) -> Void)?
    var onHover: ((Double?) -> Void)?
    var onInteraction: ((Interaction) -> Void)?
    var onRangeCommit: (() -> Void)?
    var onZoomChange: (() -> Void)?
    private(set) var selection = TimelineSelection()
    private var projection = TimelineProjection(duration: 0)
    private var frameRate = VideoTimecode.defaultFrameRate
    private let frames = TimelineFrames()
    private var tracking: NSTrackingArea?
    private var drag: Drag?
    private var edgeScroll: Timer?
    private var followAfter = ContinuousClock.now
    private let scrollbar = NSScroller()
    private let editHistory = UndoManager()

    private lazy var accessibleControls = TimelineHandle.allCases.map { TimelineAccessibilitySlider($0, timeline: self) }

    var start: Double { selection.start }
    var end: Double { selection.end }
    var position: Double { selection.position }
    var isDragging: Bool { drag != nil }
    var draggedHandle: TimelineHandle? {
        guard case let .handle(handle, _)? = drag?.target else { return nil }
        return handle
    }
    var canZoomIn: Bool { selection.duration > 0 && projection.zoom < TimelineProjection.maximumZoom }
    var canZoomOut: Bool { selection.duration > 0 && projection.zoom > 1 }
    var canUndoTrim: Bool { !isDragging && editHistory.canUndo }
    var canRedoTrim: Bool { !isDragging && editHistory.canRedo }

    private var filmRect: CGRect {
        CGRect(x: TimelineProjection.inset, y: Self.lowerInset, width: projection.visibleWidth,
               height: max(1, bounds.height - Self.rulerHeight - Self.lowerInset))
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        frames.onFrame = { [weak self] in
            guard let self else { return }
            setNeedsDisplay(filmRect)
        }
        editHistory.groupsByEvent = false
        scrollbar.scrollerStyle = .overlay
        scrollbar.controlSize = .small
        scrollbar.isHidden = true
        scrollbar.target = self
        scrollbar.action = #selector(scrollbarChanged)
        addSubview(scrollbar)
        for control in accessibleControls {
            control.isHidden = true
            addSubview(control)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.text("editor.trimTimeline"))
        setAccessibilityHelp(L10n.text("editor.trimHelp"))
        setAccessibilityIdentifier("kap2.editor.timeline")
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { selection.duration > 0 }
    override var undoManager: UndoManager? { editHistory }

    func load(asset: AVAsset? = nil, duration: Double = 0, frameDuration: Double = 1.0 / 30,
              frameRate: Int = VideoTimecode.defaultFrameRate, start: Double = 0, end: Double? = nil) {
        finishDrag()
        selection = TimelineSelection(duration: duration, frameDuration: frameDuration, start: start, end: end)
        self.frameRate = frameRate
        projection = TimelineProjection(duration: selection.duration)
        projection.resize(to: bounds.width)
        followAfter = .now
        frames.setAsset(asset)
        editHistory.removeAllActions()
        for control in accessibleControls { control.isHidden = selection.duration <= 0 }
        setAccessibilityChildren(selection.duration > 0 ? accessibleControls : [])
        viewportChanged()
        onZoomChange?()
    }

    func releaseFrames() { frames.setAsset(nil) }

    func location(of seconds: Double) -> CGFloat { projection.x(for: seconds) }

    func updatePlayback(to seconds: Double, follow: Bool) {
        guard drag == nil else { return }
        let previousX = projection.x(for: position)
        selection.updatePlayback(seconds)
        let offset = projection.offset
        if follow, ContinuousClock.now >= followAfter { projection.follow(position) }
        if offset != projection.offset {
            onHover?(nil)
            viewportChanged()
        } else {
            let changed = playheadRect(at: previousX).union(playheadRect(at: projection.x(for: position)))
            if !changed.isNull { setNeedsDisplay(changed) }
            updateAccessibilityFrames()
            refreshPointer()
        }
    }

    func zoomIn() { zoom(by: 1.5) }
    func zoomOut() { zoom(by: 1 / 1.5) }
    func fit() { changeZoom(to: 1, anchoredAt: bounds.midX) }

    private func zoom(by factor: CGFloat) {
        let x = projection.x(for: position)
        changeZoom(to: projection.zoom * factor, anchoredAt: filmRect.contains(NSPoint(x: x, y: filmRect.midY)) ? x : bounds.midX)
    }

    private func changeZoom(to zoom: CGFloat, anchoredAt x: CGFloat) {
        guard selection.duration > 0, drag == nil else { return }
        let previous = projection
        projection.setZoom(zoom, anchoredAt: x)
        guard projection != previous else { return }
        followAfter = .now.advanced(by: .seconds(1))
        onHover?(nil)
        viewportChanged()
        onZoomChange?()
    }

    override func layout() {
        super.layout()
        if projection.width != bounds.width {
            projection.resize(to: bounds.width)
            viewportChanged()
        }
        scrollbar.frame = CGRect(x: filmRect.minX, y: 0, width: filmRect.width, height: 9)
    }

    private func viewportChanged() {
        scrollbar.isHidden = projection.maximumOffset <= 0
        if !scrollbar.isHidden {
            scrollbar.doubleValue = projection.offset / projection.maximumOffset
            scrollbar.knobProportion = 1 / projection.zoom
        }
        frames.requestVisible(projection.visibleTiles())
        updateAccessibilityFrames()
        needsDisplay = true
        refreshPointer()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > TimelineProjection.inset * 2,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let strip = filmRect
        NSColor(srgbRed: 0.10, green: 0.11, blue: 0.13, alpha: 1).setFill()
        NSBezierPath(roundedRect: strip, xRadius: 6, yRadius: 6).fill()
        guard selection.duration > 0 else { return }

        context.saveGState()
        context.addPath(CGPath(roundedRect: strip, cornerWidth: 6, cornerHeight: 6, transform: nil))
        context.clip()
        for tile in projection.visibleTiles() {
            let rectangle = CGRect(x: tile.x, y: strip.minY, width: tile.width, height: strip.height)
            guard rectangle.intersects(dirtyRect) else { continue }
            if let image = frames.image(at: tile.time) {
                let scale = max(rectangle.width / CGFloat(image.width), rectangle.height / CGFloat(image.height))
                let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                context.saveGState()
                context.clip(to: rectangle)
                context.draw(image, in: CGRect(x: rectangle.midX - size.width / 2, y: rectangle.midY - size.height / 2,
                                               width: size.width, height: size.height))
                context.restoreGState()
            }
            NSColor.white.withAlphaComponent(0.11).setFill()
            CGRect(x: rectangle.minX, y: rectangle.minY, width: 1, height: rectangle.height).fill()
        }
        let left = min(max(strip.minX, projection.x(for: start)), strip.maxX)
        let right = min(max(strip.minX, projection.x(for: end)), strip.maxX)
        NSColor.black.withAlphaComponent(0.62).setFill()
        CGRect(x: strip.minX, y: strip.minY, width: left - strip.minX, height: strip.height).fill()
        CGRect(x: right, y: strip.minY, width: strip.maxX - right, height: strip.height).fill()
        context.restoreGState()

        drawTrimFrame(in: strip, context: context)
        let playhead = projection.x(for: position)
        if playhead >= strip.minX && playhead <= strip.maxX {
            let scale = window?.backingScaleFactor ?? 1
            let originX = ((playhead - 0.5) * scale).rounded() / scale
            let top = bounds.maxY - 0.5
            let base = strip.minY - 1
            let stem = CGRect(x: originX, y: base, width: 1, height: top - 5 - base)
            let marker = NSBezierPath()
            marker.move(to: CGPoint(x: stem.midX - 4.5, y: top))
            marker.line(to: CGPoint(x: stem.midX + 4.5, y: top))
            marker.line(to: CGPoint(x: stem.midX + 4.5, y: top - 3))
            marker.line(to: CGPoint(x: stem.midX, y: top - 7))
            marker.line(to: CGPoint(x: stem.midX - 4.5, y: top - 3))
            marker.close()
            NSColor.black.withAlphaComponent(0.55).setFill()
            stem.insetBy(dx: -0.5, dy: 0).fill()
            NSColor.black.withAlphaComponent(0.55).setStroke()
            marker.lineWidth = 1
            marker.lineJoinStyle = .round
            marker.stroke()
            NSColor.white.setFill()
            stem.fill()
            marker.fill()
        }
        drawRuler()
    }

    private func drawTrimFrame(in strip: CGRect, context: CGContext) {
        guard projection.x(for: start) <= strip.maxX, projection.x(for: end) >= strip.minX else { return }
        let startHandle = trimHandleFrame(for: .start, width: Self.trimHandleWidth)
        let endHandle = trimHandleFrame(for: .end, width: Self.trimHandleWidth)
        let openingRadius: CGFloat = 8
        // Extend offscreen corners past the viewport so the frame stays open at clipped ends.
        let left = startHandle?.maxX ?? strip.minX - openingRadius
        let right = endHandle?.minX ?? strip.maxX + openingRadius
        let selectionRect = CGRect(x: left, y: strip.minY, width: right - left, height: strip.height)
        let outline = selectionRect.insetBy(dx: -Self.trimHandleWidth, dy: 0)
        let opening = selectionRect.insetBy(dx: 0, dy: 2)
        let clipLeft = startHandle?.minX ?? strip.minX
        let clipRight = endHandle?.maxX ?? strip.maxX

        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: CGRect(x: clipLeft, y: strip.minY, width: clipRight - clipLeft, height: strip.height))
        Self.trimColor.setFill()
        context.addPath(CGPath(roundedRect: outline, cornerWidth: 6, cornerHeight: 6, transform: nil))
        if !opening.isEmpty {
            context.addPath(CGPath(roundedRect: opening, cornerWidth: openingRadius, cornerHeight: openingRadius,
                                   transform: nil))
        }
        context.fillPath(using: .evenOdd)

        NSColor.white.setFill()
        for handle in [startHandle, endHandle].compactMap({ $0 }) {
            let grip = CGRect(x: handle.midX - 1, y: handle.midY - 8, width: 2, height: 16)
            NSBezierPath(roundedRect: grip, xRadius: 1, yRadius: 1).fill()
        }
    }

    private func trimHandleFrame(for handle: TimelineHandle, width: CGFloat) -> CGRect? {
        guard handle != .playhead else { return nil }
        let strip = filmRect
        let x = projection.x(for: selection.value(for: handle))
        guard x >= strip.minX - 0.001, x <= strip.maxX + 0.001 else { return nil }
        let edge = min(max(x, strip.minX), strip.maxX)
        return CGRect(x: handle == .start ? edge - width : edge,
                      y: strip.minY, width: width, height: strip.height)
    }

    private func trimHandle(at point: CGPoint) -> TimelineHandle? {
        let strip = filmRect
        guard point.y >= strip.minY, point.y <= strip.maxY else { return nil }
        let startHandle = trimHandleFrame(for: .start, width: Self.trimHandleHitWidth)
        let endHandle = trimHandleFrame(for: .end, width: Self.trimHandleHitWidth)
        if startHandle?.contains(point) == true { return .start }
        if endHandle?.contains(point) == true { return .end }
        let startDistance = startHandle.map { abs(point.x - $0.maxX) } ?? .infinity
        let endDistance = endHandle.map { abs(point.x - $0.minX) } ?? .infinity
        guard min(startDistance, endDistance) <= 8 else { return nil }
        return startDistance <= endDistance ? .start : .end
    }

    private func drawRuler() {
        let interval = projection.majorTickInterval(frameDuration: selection.frameDuration)
        let strip = filmRect
        let labelY = strip.maxY + 3
        let first = Int(ceil(projection.time(at: strip.minX) / interval))
        let last = Int(floor(projection.time(at: strip.maxX) / interval))
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let tickY = labelY + ceil(-font.descender)
        let tickHeight = ceil(font.capHeight)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: EditorTimelinePalette.rulerLabels
        ]
        let reachesEnd = projection.x(for: selection.duration) <= strip.maxX + 0.001
        let endLabel = VideoTimecode.format(selection.duration, frameRate: frameRate) as NSString
        let endLabelX = strip.maxX - endLabel.size(withAttributes: attributes).width - 4
        if reachesEnd {
            endLabel.draw(at: CGPoint(x: endLabelX, y: labelY), withAttributes: attributes)
        }
        guard first <= last else { return }
        let limit = reachesEnd ? endLabelX - 5 : strip.maxX
        for index in first...last {
            let time = Double(index) * interval
            let x = projection.x(for: time)
            guard x + 1 <= limit else { break }
            let name = VideoTimecode.format(time, frameRate: frameRate) as NSString
            let width = name.size(withAttributes: attributes).width
            EditorTimelinePalette.rulerTicks.setFill()
            CGRect(x: x, y: tickY, width: 1, height: tickHeight).fill()
            if x + width + 4 < limit {
                name.draw(at: CGPoint(x: x + 4, y: labelY), withAttributes: attributes)
            }
        }
    }

    private func playheadRect(at x: CGFloat) -> CGRect {
        let base = filmRect.minY - 2
        return CGRect(x: x - 6, y: base, width: 12, height: bounds.maxY - base).intersection(bounds)
    }

    private func pointerTarget(at point: CGPoint, modifiers: NSEvent.ModifierFlags) -> PointerTarget? {
        guard selection.duration > 0, cursorHitRect.contains(point) else { return nil }
        if let handle = trimHandle(at: point) { return .trim(handle) }

        let strip = filmRect
        guard point.x >= strip.minX, point.x <= strip.maxX, point.y >= strip.minY - 1 else { return nil }
        if modifiers.contains(.option), strip.contains(point),
           projection.x(for: start)...projection.x(for: end) ~= point.x {
            return .range
        }

        let playhead = projection.x(for: position)
        let onPlayhead = playhead >= strip.minX && playhead <= strip.maxX
            && abs(point.x - playhead) <= 6
        return .seek(onPlayhead: onPlayhead)
    }

    private func pointer(at point: CGPoint, modifiers: NSEvent.ModifierFlags) -> NSCursor {
        if let drag {
            if case let .handle(handle, _) = drag.target, handle != .playhead { return .columnResize }
            return .closedHand
        }
        return pointerTarget(at: point, modifiers: modifiers)?.cursor ?? .arrow
    }

    func refreshPointer(modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        guard let window, window.isKeyWindow, window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard cursorHitRect.contains(point) else { return }
        let cursor = pointer(at: point, modifiers: modifiers)
        if NSCursor.current !== cursor { cursor.set() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = nil
        let rect = cursorHitRect
        guard !rect.isEmpty else { return }
        let area = NSTrackingArea(rect: rect, options: [.activeInKeyWindow, .cursorUpdate, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func cursorUpdate(with event: NSEvent) {
        let point = local(event)
        guard cursorHitRect.contains(point) else { return }
        pointer(at: point, modifiers: event.modifierFlags).set()
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        let point = local(event)
        guard drag == nil, cursorHitRect.contains(point) else { return }
        let target = pointerTarget(at: point, modifiers: event.modifierFlags)
        (target?.cursor ?? .arrow).set()
        onHover?(target == nil ? nil : projection.time(at: point.x))
    }

    override func mouseExited(with event: NSEvent) { onHover?(nil) }

    override func mouseDown(with event: NSEvent) {
        let point = local(event)
        guard let hit = pointerTarget(at: point, modifiers: event.modifierFlags) else { return }
        window?.makeFirstResponder(self)
        onHover?(nil)
        let target: DragTarget = switch hit {
        case let .trim(handle):
            .handle(handle, grabOffset: point.x - projection.x(for: selection.value(for: handle)))
        case .range:
            .range(anchor: projection.time(at: point.x))
        case .seek:
            .handle(.playhead, grabOffset: 0)
        }
        drag = Drag(target: target, original: selection, point: point.x)
        pointer(at: point, modifiers: event.modifierFlags).set()
        onInteraction?(.began)
        if case .handle(.playhead, _) = target { updateDrag(at: point.x) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard drag != nil else { return }
        let point = local(event)
        updateDrag(at: point.x)
        pointer(at: point, modifiers: event.modifierFlags).set()
        if edgeScroll == nil, projection.maximumOffset > 0 {
            let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.panAtDragEdge() }
            }
            edgeScroll = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    override func mouseUp(with event: NSEvent) {
        finishDrag(commitsSeek: true)
        pointer(at: local(event), modifiers: event.modifierFlags).set()
    }

    private func updateDrag(at x: CGFloat) {
        guard var drag else { return }
        drag.point = x
        self.drag = drag
        var value = selection
        switch drag.target {
        case let .handle(handle, offset):
            value.set(handle, to: projection.time(at: x - offset))
        case let .range(anchor):
            value = drag.original
            value.translate(by: projection.time(at: x) - anchor)
        }
        apply(value)
    }

    private func panAtDragEdge() {
        guard let drag else { return }
        let left = filmRect.minX + 20
        let right = filmRect.maxX - 20
        let distance = drag.point < left ? drag.point - left : max(0, drag.point - right)
        let offset = projection.offset
        projection.scroll(to: offset + min(24, max(-24, distance * 0.27)))
        if projection.offset != offset {
            viewportChanged()
            updateDrag(at: drag.point)
        }
    }

    @discardableResult
    func cancelDrag() -> Bool {
        guard let drag else { return false }
        apply(drag.original)
        finishDrag()
        refreshPointer()
        return true
    }

    private func finishDrag(commitsSeek: Bool = false) {
        guard let drag else { return }
        edgeScroll?.invalidate()
        edgeScroll = nil
        let rangeChanged = selection.trimRange != drag.original.trimRange
        if rangeChanged {
            var updated = selection
            updated.returnPlayheadToTrimStartIfOutside()
            apply(updated)
        }
        self.drag = nil
        if rangeChanged { commitRange(previous: drag.original.trimRange) }
        switch drag.target {
        case .handle(.playhead, _):
            onInteraction?(commitsSeek ? .seekCompleted : .ended(preservingPlayhead: false))
        case .handle:
            onInteraction?(.trimCompleted)
        case .range:
            onInteraction?(.ended(preservingPlayhead: selection.position == drag.original.position))
        }
    }

    private func apply(_ value: TimelineSelection) {
        let previous = selection
        guard previous != value else { return }
        selection = value
        needsDisplay = true
        updateAccessibilityFrames()
        if drag == nil { refreshPointer() }
        onEdit?(previous.trimRange != value.trimRange, previous.position != value.position)
    }

    private func applyAndCommit(_ value: TimelineSelection) {
        let previous = selection.trimRange
        apply(value)
        if selection.trimRange != previous { commitRange(previous: previous) }
    }

    private func restoreRange(_ range: ClosedRange<Double>) {
        var value = selection
        value.restoreTrim(range)
        applyAndCommit(value)
    }

    private func commitRange(previous: ClosedRange<Double>) {
        let createsGroup = !editHistory.isUndoing && !editHistory.isRedoing
        if createsGroup { editHistory.beginUndoGrouping() }
        editHistory.registerUndo(withTarget: self) { timeline in
            MainActor.assumeIsolated { timeline.restoreRange(previous) }
        }
        if createsGroup { editHistory.endUndoGrouping() }
        onRangeCommit?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard selection.duration > 0, !isDragging else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(title: L10n.text("editor.timeline.resetTrim"), action: #selector(resetTrim), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }

    @objc private func resetTrim() {
        onHover?(nil)
        restoreRange(0...selection.duration)
    }

    override func scrollWheel(with event: NSEvent) {
        guard selection.duration > 0, drag == nil else { return }
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
            let speed = event.hasPreciseScrollingDeltas ? 0.012 : 0.1
            changeZoom(to: projection.zoom * exp(delta * speed), anchoredAt: local(event).x)
        } else if projection.maximumOffset > 0 {
            let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
            pan(to: projection.offset - delta * (event.hasPreciseScrollingDeltas ? 1 : 10))
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func magnify(with event: NSEvent) {
        changeZoom(to: projection.zoom * (1 + event.magnification), anchoredAt: local(event).x)
    }

    @objc private func scrollbarChanged() { pan(to: scrollbar.doubleValue * projection.maximumOffset) }

    private func pan(to offset: CGFloat) {
        guard drag == nil else { return }
        followAfter = .now.advanced(by: .seconds(1))
        projection.scroll(to: offset)
        onHover?(nil)
        viewportChanged()
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        switch event {
        case let key where DesktopShortcut.undo.matches(key): undoTrim()
        case let key where DesktopShortcut.redo.matches(key): redoTrim()
        case let key where DesktopShortcut.zoomIn.matches(key) || DesktopShortcut.plus.matches(key): zoomIn()
        case let key where DesktopShortcut.zoomOut.matches(key): zoomOut()
        case let key where DesktopShortcut.fit.matches(key): fit()
        case let key where DesktopShortcut.setIn.matches(key): edit(.start, to: position)
        case let key where DesktopShortcut.setOut.matches(key): edit(.end, to: position)
        default:
            let arrow = event.charactersIgnoringModifiers
            guard flags.intersection([.command, .control]).isEmpty,
                  arrow == DesktopShortcut.left.key || arrow == DesktopShortcut.right.key else {
                super.keyDown(with: event)
                return
            }
            let handle: TimelineHandle = flags.contains(.option) ? .start : flags.contains(.shift) ? .end : .playhead
            _ = step(handle, direction: arrow == DesktopShortcut.left.key ? -1 : 1)
        }
    }

    @objc func undoTrim() {
        guard canUndoTrim else { return }
        window?.makeFirstResponder(self)
        editHistory.undo()
    }

    @objc func redoTrim() {
        guard canRedoTrim else { return }
        window?.makeFirstResponder(self)
        editHistory.redo()
    }

    func canTrimAtPlayhead(_ handle: TimelineHandle) -> Bool {
        !isDragging && selection.trimmingAtPlayhead(handle) != nil
    }

    func trimAtPlayhead(_ handle: TimelineHandle) {
        guard !isDragging, let value = selection.trimmingAtPlayhead(handle) else { return }
        window?.makeFirstResponder(self)
        applyCommand(value, focusedOn: handle)
    }

    fileprivate func step(_ handle: TimelineHandle, direction: Double) -> Bool {
        guard selection.duration > 0 else { return false }
        var value = selection
        value.step(handle, direction: direction)
        applyCommand(value, focusedOn: handle)
        return true
    }

    fileprivate func edit(_ handle: TimelineHandle, to seconds: Double) {
        var value = selection
        value.set(handle, to: seconds)
        applyCommand(value, focusedOn: handle)
    }

    private func applyCommand(_ value: TimelineSelection, focusedOn handle: TimelineHandle) {
        onHover?(nil)
        var updated = value
        if updated.trimRange != selection.trimRange { updated.returnPlayheadToTrimStartIfOutside() }
        applyAndCommit(updated)
        let position = updated.value(for: handle)
        let x = projection.x(for: position)
        if x < filmRect.minX || x > filmRect.maxX {
            projection.follow(position)
            viewportChanged()
        }
    }

    private func local(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    private func updateAccessibilityFrames() {
        guard selection.duration > 0 else { return }
        for control in accessibleControls {
            if let frame = trimHandleFrame(for: control.handle, width: Self.trimHandleHitWidth) {
                control.frame = frame.insetBy(dx: -1, dy: 0).intersection(bounds)
            } else {
                let x = min(max(filmRect.minX, projection.x(for: selection.value(for: control.handle))), filmRect.maxX)
                control.frame = CGRect(x: x - 7, y: filmRect.minY, width: 14, height: filmRect.height)
            }
        }
    }
}

@MainActor
private final class TimelineAccessibilitySlider: NSView {
    let handle: TimelineHandle
    private weak var timeline: EditorTimeline?

    init(_ handle: TimelineHandle, timeline: EditorTimeline) {
        self.handle = handle
        self.timeline = timeline
        super.init(frame: .zero)
        setAccessibilityParent(timeline)
        setAccessibilityRole(.slider)
        setAccessibilityElement(true)
        let label = switch handle {
        case .playhead: "editor.timeline.position"
        case .start: "editor.timeline.start"
        case .end: "editor.timeline.end"
        }
        setAccessibilityLabel(L10n.text(label))
        setAccessibilityIdentifier("kap2.editor.timeline.\(handle)")
    }

    required init?(coder: NSCoder) { nil }

    // The strip owns pointer hit testing. These views expose the three controls to assistive technology.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityValue() -> Any? { timeline?.selection.value(for: handle) }
    override func accessibilityMinValue() -> Any? { timeline?.selection.limits(for: handle).lowerBound }
    override func accessibilityMaxValue() -> Any? { timeline?.selection.limits(for: handle).upperBound }

    override func setAccessibilityValue(_ value: Any?) {
        if let seconds = value as? Double { timeline?.edit(handle, to: seconds) }
    }

    override func accessibilityPerformIncrement() -> Bool { timeline?.step(handle, direction: 1) ?? false }
    override func accessibilityPerformDecrement() -> Bool { timeline?.step(handle, direction: -1) ?? false }
}
