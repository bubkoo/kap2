import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

enum CaptureRegion {
    case display(CGDirectDisplayID, CGRect?)
    case window(SCWindow)
}

private typealias SelectionSurface = (display: CGDirectDisplayID, window: NSWindow, view: SelectionView)

@MainActor
final class RegionPicker: NSObject {
    private enum Mode { case region, window, fullscreen }
    private var windows: [SelectionSurface] = []
    private var overlays = [CGDirectDisplayID: SelectionView]()
    private var activeDisplay: CGDirectDisplayID?
    private var areaDisplay: CGDirectDisplayID?
    private var displayBeforeDrag: CGDirectDisplayID?
    private let initial: CaptureRegion?
    private let recentAreas: [(display: CGDirectDisplayID, rect: CGRect)]
    private let complete: (CaptureRegion?, RecordingSelectionOverlay?) -> Void
    private var mode = Mode.region
    private var advanced = false
    private var selectedWindow: SCWindow?
    private var windowPicker: WindowPicker?
    private var recentWindowRestore: Task<Void, Never>?
    private var windowActivation: Task<Void, Never>?
    private var toolbarFocusOwner: pid_t?
    private var waitingForWindowAccess = false
    private let areaControls = AreaControls()
    private let dimensions = NSTextField(labelWithString: "")
    private let areaButton = NSButton()
    private let windowButton = NSButton()
    private let record = NSButton()
    private let fullScreenButton = NSButton()
    private var toolbar: NSPanel?
    private var toolbarHiddenForDrag = false
    private var keyMonitor: Any?
    private var finished = false

    init(initial: CaptureRegion?, recentAreas: [(display: CGDirectDisplayID, rect: CGRect)],
         complete: @escaping (CaptureRegion?, RecordingSelectionOverlay?) -> Void) {
        self.initial = initial
        self.recentAreas = recentAreas
        self.complete = complete
        super.init()
    }

    func show(restoringWindow findWindow: (() async -> SCWindow?)? = nil) {
        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            guard let displayID = screen.captureDisplayID else { continue }
            let window = SelectionWindow(contentRect: screen.frame, styleMask: .borderless,
                                         backing: .buffered, defer: false, screen: screen)
            window.setFrame(screen.frame, display: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.title = L10n.text("area.capture")
            window.setAccessibilityLabel(window.title)
            window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 2)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isReleasedWhenClosed = false
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.wantsLayer = true
            view.onDragStarted = { [weak self] in self?.displayBeforeDrag = self?.activeDisplay }
            view.onSelection = { [weak self] in self?.selectDisplay(displayID) }
            view.onCancel = { [weak self] in self?.cancelCurrentStep() }
            window.contentView = view
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.group)
            view.setAccessibilityLabel(L10n.text("area.accessibility"))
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
        guard let display = activeDisplay ?? windows.first?.0 else {
            finish(nil)
            return
        }
        activeDisplay = display
        switch initial {
        case let .display(display, area):
            if let area {
                setArea(area, on: display)
            } else if overlays[display] != nil {
                activeDisplay = display
                mode = .fullscreen
            }
        case let .window(window):
            setWindow(window)
        case nil:
            if let findWindow { restoreRecentWindow(using: findWindow) }
        }
        if mode == .region { enterAreaMode() }
        makeToolbar(on: activeView?.window?.screen ?? NSScreen.main)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = event.window, NSApp.modalWindow == nil,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return event }
            if let windowPicker = self.windowPicker {
                guard window === windowPicker.window, event.keyCode == kVK_Escape else { return event }
                if !event.isARepeat { windowPicker.close() }
                return nil
            }
            guard window === self.toolbar || self.windows.contains(where: { $0.1 === window }) else { return event }
            if event.keyCode == kVK_Escape {
                if !event.isARepeat { self.cancelCurrentStep() }
                return nil
            }
            if event.keyCode == kVK_Return || event.keyCode == kVK_ANSI_KeypadEnter,
               self.record.isEnabled, self.toolbar?.firstResponder.flatMap({ $0 as? NSTextView })?.isFieldEditor != true {
                self.startRecording()
                return nil
            }
            return event
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(cancelSelection),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appDidResignActive),
            name: NSApplication.didResignActiveNotification, object: NSApp)
    }

    func focus() {
        guard !waitingForWindowAccess else { return }
        NSApp.activate(ignoringOtherApps: true)
        if let windowPicker { windowPicker.window?.makeKeyAndOrderFront(nil) }
        else if toolbarHiddenForDrag { activeView?.window?.makeKey() }
        else { toolbar?.makeKeyAndOrderFront(nil) }
    }

    private func makeToolbar(on screen: NSScreen?) {
        areaControls.onRatioChanged = { [weak self] in self?.changeRatio() }
        areaControls.onGuidesChanged = { [weak self] in self?.refresh(placeToolbar: false) }
        areaControls.onEdit = { [weak self] field, value in self?.editArea(field, value: value) }
        areaControls.onRecent = { [weak self] index in self?.restoreRecentArea(index) }
        areaControls.setRecentTitles(recentAreas.map { area in
            let scale = overlays[area.display]?.pixelScale ?? 1
            let size = pixelDimensions(area.rect, scale: scale)
            let position = "\(Int((area.rect.minX * scale).rounded())), \(Int((area.rect.minY * scale).rounded()))"
            return "\(size)  ·  \(position)"
        })
        dimensions.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        dimensions.textColor = .secondaryLabelColor
        dimensions.lineBreakMode = .byTruncatingTail
        dimensions.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configure(areaButton, symbol: "crop", title: L10n.text("area.options"), action: #selector(toggleAreaOptions))
        configure(windowButton, symbol: "macwindow", title: L10n.text("window.select"), action: #selector(showWindows))
        configure(record, symbol: "record.circle", title: L10n.text("recording.record"), action: #selector(startRecording), size: 38)
        record.contentTintColor = .systemRed
        configure(fullScreenButton, symbol: "viewfinder", title: L10n.text("recording.fullScreen"), action: #selector(toggleFullScreen))
        let more = NSButton()
        configure(more, symbol: "ellipsis", title: L10n.text("common.moreOptions"), action: #selector(showOptions))
        let controls = NSStackView(views: [areaButton, windowButton, record, fullScreenButton, more])
        controls.alignment = .centerY
        controls.distribution = .fillEqually
        controls.spacing = 10
        let controlHeight: CGFloat = 48
        NSLayoutConstraint.activate(controls.arrangedSubviews.map { $0.heightAnchor.constraint(equalToConstant: controlHeight) })
        let bubble = Kap2SurfaceStack(views: [controls, areaControls, dimensions])
        bubble.orientation = .vertical
        bubble.alignment = .centerX
        bubble.spacing = 6
        let inset: CGFloat = 16
        bubble.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        bubble.style(cornerRadius: 26, floating: true, showsBorder: false)

        let width: CGFloat = 344
        let panel = SelectionPanel(contentRect: CGRect(x: 0, y: 0, width: width, height: controlHeight + 2 * inset),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = L10n.text("recording.toolbar")
        panel.setAccessibilityLabel(panel.title)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.contentView = bubble
        NSLayoutConstraint.activate([
            bubble.widthAnchor.constraint(equalToConstant: width),
            controls.widthAnchor.constraint(equalTo: bubble.widthAnchor, constant: -2 * inset),
            controls.heightAnchor.constraint(equalToConstant: controlHeight),
            areaControls.widthAnchor.constraint(equalTo: controls.widthAnchor),
            dimensions.widthAnchor.constraint(lessThanOrEqualTo: controls.widthAnchor)
        ])
        if let screen {
            panel.setFrameOrigin(CGPoint(x: screen.visibleFrame.midX - panel.frame.width / 2,
                                         y: screen.visibleFrame.minY + 35))
        }
        toolbar = panel
        refresh()
        panel.initialFirstResponder = areaButton
        panel.makeKeyAndOrderFront(nil)
    }

    private func configure(_ button: NSButton, symbol: String, title: String, action: Selector, size: CGFloat = 20) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.target = self
        button.action = action
        button.toolTip = title
        button.setAccessibilityLabel(title)
    }

    private func selectDisplay(_ id: CGDirectDisplayID) {
        guard windowPicker == nil, mode != .window else { return }
        activeDisplay = id
        if mode == .region { areaDisplay = id }
        refresh()
    }

    private func restoreRecentWindow(using findWindow: @escaping () async -> SCWindow?) {
        mode = .window
        recentWindowRestore = Task { [weak self] in
            let window = await findWindow()
            guard let self, !Task.isCancelled else { return }
            recentWindowRestore = nil
            if let window { setWindow(window) }
            else { enterAreaMode() }
            refresh()
        }
    }

    private func cancelRecentWindowRestore() {
        recentWindowRestore?.cancel()
        recentWindowRestore = nil
    }

    @objc private func toggleAreaOptions() {
        cancelRecentWindowRestore()
        resetWindowActivation()
        advanced = mode != .region || !advanced
        if mode != .region { enterAreaMode() }
        refresh()
    }

    @objc private func showWindows() {
        guard windowPicker == nil, let toolbar, let screen = toolbar.screen ?? NSScreen.main else { return }
        cancelRecentWindowRestore()
        windowActivation?.cancel()
        toolbarFocusOwner = nil
        let picker = WindowPicker(screen: screen, level: toolbar.level,
                                  chosenID: mode == .window ? selectedWindow?.windowID : nil) { [weak self] window in
            guard let self, !self.finished else { return }
            self.windowPicker = nil
            if let window { self.setWindow(window) }
            else if self.mode == .window, self.selectedWindow == nil { self.enterAreaMode() }
            self.refresh(placeToolbar: false)
            self.restoreSelection()
            if window != nil { self.bringSelectedWindowForward() }
        }
        windowPicker = picker
        hideSelection()
        NSApp.activate()
        picker.present()
    }

    private func hideSelection() {
        toolbar?.orderOut(nil)
        for (_, overlay, _) in windows { overlay.orderOut(nil) }
    }

    private func restoreSelection() {
        for (_, overlay, _) in windows { overlay.orderFrontRegardless() }
        positionToolbar()
        toolbar?.makeKeyAndOrderFront(nil)
    }

    private func setWindow(_ window: SCWindow) {
        resetWindowActivation()
        mode = .window
        selectedWindow = window
        let largest = windows.max { lhs, rhs in
            let left = CGDisplayBounds(lhs.0).intersection(window.frame)
            let right = CGDisplayBounds(rhs.0).intersection(window.frame)
            return left.width * left.height < right.width * right.height
        }
        activeDisplay = largest?.0 ?? activeDisplay
    }

    private func bringSelectedWindowForward() {
        guard mode == .window, let selectedWindow else { return }
        resetWindowActivation()
        windowActivation = Task { [weak self] in
            var result = await WindowActivation.bringForward(selectedWindow)
            guard !Task.isCancelled else { return }
            if result == .needsAccessibility {
                self?.waitingForWindowAccess = true
                self?.hideSelection()
                let granted = await PermissionHelpPanel.requestAccess(to: .accessibility)
                guard let self, !Task.isCancelled else { return }
                self.waitingForWindowAccess = false
                NSApp.activate(ignoringOtherApps: true)
                self.restoreSelection()
                if granted { result = await WindowActivation.bringForward(selectedWindow) }
            }
            guard let self, !Task.isCancelled else { return }
            windowActivation = nil
            waitingForWindowAccess = false
            dimensions.toolTip = result == .raised ? nil : L10n.text("window.raiseFailed")
            if result == .raised {
                toolbarFocusOwner = selectedWindow.owningApplication?.processID
                if !NSApp.isActive { focusToolbar() }
            }
        }
    }

    @objc private func appDidResignActive() {
        guard toolbarFocusOwner != nil else { return }
        // The workspace can announce the front app before AppKit releases our key window.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.focusToolbar() }
        }
    }

    private func focusToolbar() {
        guard let owner = toolbarFocusOwner else { return }
        toolbarFocusOwner = nil
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == owner { toolbar?.makeKey() }
    }

    private func resetWindowActivation() {
        windowActivation?.cancel()
        windowActivation = nil
        toolbarFocusOwner = nil
        waitingForWindowAccess = false
        dimensions.toolTip = nil
    }

    private func title(of window: SCWindow) -> String {
        let app = window.owningApplication?.applicationName ?? L10n.text("window.fallback")
        guard let title = window.title, !title.isEmpty, title != app else { return app }
        return "\(app) · \(title)"
    }

    @objc private func toggleFullScreen() {
        cancelRecentWindowRestore()
        resetWindowActivation()
        if mode == .fullscreen { enterAreaMode() }
        else { mode = .fullscreen }
        refresh()
    }

    @objc private func showOptions(_ sender: NSButton) { RecorderMenu.shared.showOptions(from: sender) }

    private func changeRatio() {
        if let activeView { activeView.applyRatio(areaControls.ratio) }
        refresh()
    }

    private var activeView: SelectionView? { activeDisplay.flatMap { overlays[$0] } }

    private func enterAreaMode() {
        mode = .region
        if let areaDisplay, let view = overlays[areaDisplay], AreaGeometry.isRecordable(view.selection) {
            activeDisplay = areaDisplay
        } else if let recent = recentAreas.first(where: { overlays[$0.display] != nil }) {
            setArea(recent.rect, on: recent.display)
        } else if let activeDisplay, let view = activeView {
            setArea(AreaGeometry.defaultSelection(in: view.bounds), on: activeDisplay)
        }
    }

    private func setArea(_ area: CGRect, on display: CGDirectDisplayID) {
        guard let view = overlays[display] else { return }
        areaDisplay = display
        activeDisplay = display
        view.restore(area)
    }

    private func restoreRecentArea(_ index: Int) {
        guard recentAreas.indices.contains(index) else { return }
        let area = recentAreas[index]
        areaControls.resetRatio()
        setArea(area.rect, on: area.display)
        refresh()
    }

    private func editArea(_ field: AreaControls.Field, value: CGFloat) {
        guard mode == .region, let view = activeView, AreaGeometry.isRecordable(view.selection) else { return }
        view.edit(field, to: value / view.pixelScale, ratio: areaControls.ratio)
        refresh()
    }

    private func refresh(placeToolbar: Bool = true) {
        areaControls.isHidden = !(mode == .region && advanced)
        dimensions.isHidden = mode != .window
        areaButton.contentTintColor = mode == .region && advanced ? .controlAccentColor : .labelColor
        windowButton.contentTintColor = mode == .window ? .controlAccentColor : .labelColor
        fullScreenButton.contentTintColor = mode == .fullscreen ? .controlAccentColor : .labelColor
        for (id, _, view) in windows {
            view.ratio = areaControls.ratio
            view.guides = areaControls.guides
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

        let view = activeView
        let selection = view?.selection ?? .zero
        areaControls.update(area: selection, scale: view?.pixelScale ?? 1)
        if mode == .window {
            record.isEnabled = selectedWindow != nil
            dimensions.stringValue = selectedWindow.map(title(of:))
                ?? L10n.text(recentWindowRestore == nil ? "window.none" : "window.loading")
        } else {
            record.isEnabled = mode == .fullscreen ? view != nil : AreaGeometry.isRecordable(selection)
        }
        if placeToolbar { updateToolbarForSelection() }
    }

    private func updateToolbarForSelection() {
        if activeView?.isDragging == true {
            if !toolbarHiddenForDrag {
                toolbarHiddenForDrag = true
                toolbar?.orderOut(nil)
                activeView?.window?.makeKey()
            }
            return
        }
        positionToolbar()
        if toolbarHiddenForDrag {
            toolbarHiddenForDrag = false
            toolbar?.orderFrontRegardless()
        }
    }

    private func positionToolbar() {
        guard let toolbar, let content = toolbar.contentView, let view = activeView,
              let overlay = view.window, let screen = overlay.screen else { return }
        let available = screen.visibleFrame.insetBy(dx: 12, dy: 10)
        let height = ceil(content.fittingSize.height)
        var frame = toolbar.frame
        frame.size.height = height
        frame.origin = CGPoint(x: available.midX - frame.width / 2, y: available.minY + 24)
        if mode == .region, AreaGeometry.isRecordable(view.selection) {
            let selection = overlay.convertToScreen(view.convert(view.selection, to: nil))
            frame.origin.x = selection.midX - frame.width / 2
            let below = selection.minY - height - 10
            let above = selection.maxY + 10
            frame.origin.y = below >= available.minY || above + height > available.maxY ? below : above
        }
        frame.origin.x = min(max(available.minX, frame.minX), available.maxX - frame.width)
        frame.origin.y = min(max(available.minY, frame.minY), available.maxY - frame.height)
        guard frame != toolbar.frame else { return }
        if frame.size == toolbar.frame.size {
            toolbar.setFrameOrigin(frame.origin)
        } else {
            toolbar.setFrame(frame, display: true)
        }
    }

    @objc private func startRecording() {
        guard !toolbarHiddenForDrag else { return }
        switch mode {
        case .region:
            guard let id = activeDisplay, let view = activeView, AreaGeometry.isRecordable(view.selection) else { return }
            finish(.display(id, view.selection))
        case .window:
            if let selectedWindow { finish(.window(selectedWindow)) }
        case .fullscreen:
            if let activeDisplay { finish(.display(activeDisplay, nil)) }
        }
    }

    @objc private func cancelSelection() {
        if !waitingForWindowAccess { finish(nil) }
    }

    private func cancelCurrentStep() {
        if activeView?.cancelDrag() == true {
            activeDisplay = displayBeforeDrag ?? activeDisplay
            areaDisplay = activeDisplay
            refresh()
        } else if areaControls.cancelFieldEdit() {
            toolbar?.makeFirstResponder(areaButton)
        } else if mode == .region, advanced {
            advanced = false
            refresh()
        } else {
            finish(nil)
        }
    }

    func finish(_ selection: CaptureRegion?) {
        guard !finished else { return }
        finished = true
        cancelRecentWindowRestore()
        windowActivation?.cancel()
        windowPicker?.close()
        windowPicker = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        let recordingOverlay: RecordingSelectionOverlay?
        switch selection {
        case let .display(id, area?)?:
            recordingOverlay = windows.first { $0.display == id }
                .map { RecordingSelectionOverlay(area: area, surface: $0) }
        case let .display(id, nil)?:
            recordingOverlay = RecordingSelectionOverlay(display: id)
        case let .window(window)?:
            recordingOverlay = RecordingSelectionOverlay(window: window, surfaces: windows)
        default:
            recordingOverlay = nil
        }
        toolbar?.close()
        toolbar = nil
        for surface in windows where recordingOverlay?.contains(surface.window) != true {
            surface.window.close()
        }
        windows.removeAll()
        overlays.removeAll()
        complete(selection, recordingOverlay)
    }
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class SelectionWindow: NSWindow {
    override var canBecomeKey: Bool { !ignoresMouseEvents }
}

@MainActor
final class RecordingSelectionOverlay {
    private let surfaces: [SelectionSurface]
    private let displays: [CGDirectDisplayID]
    private let stopPanel = RecordingStopPanel()
    private var tracking: Task<Void, Never>?
    private var selectionFrame: CGRect?

    fileprivate init(area: CGRect, surface: SelectionSurface) {
        surfaces = [surface]
        displays = [surface.display]
        prepareSurfaces(title: L10n.text("area.recording"))
        surface.view.showRecordingArea(area, animated: true)
        updateSelectionFrame(area, on: surface.display)
    }

    fileprivate init(display: CGDirectDisplayID) {
        surfaces = []
        displays = [display]
        setSelectionFrame(CGDisplayBounds(display))
    }

    fileprivate init?(window: SCWindow, surfaces: [SelectionSurface]) {
        guard let owner = window.owningApplication?.processID,
              let location = WindowLocation(id: window.windowID, owner: owner) else { return nil }
        self.surfaces = surfaces
        displays = surfaces.map(\.display)
        prepareSurfaces(title: L10n.text("window.recording"))
        updateWindow(location.frame(), animated: true)
        tracking = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                try? await Task.sleep(for: .milliseconds(33), tolerance: .milliseconds(5))
                guard !Task.isCancelled else { return }
                self?.updateWindow(location.frame())
            }
        }
    }

    private func prepareSurfaces(title: String) {
        for (_, window, view) in surfaces {
            window.title = title
            window.setAccessibilityLabel(title)
            window.ignoresMouseEvents = true
            window.initialFirstResponder = nil
            view.setAccessibilityElement(false)
            window.makeFirstResponder(nil)
        }
    }

    private func updateWindow(_ frame: CGRect?, animated: Bool = false) {
        for (id, window, view) in surfaces {
            let display = CGDisplayBounds(id)
            guard let frame, display.intersects(frame) else {
                if window.isVisible { window.orderOut(nil) }
                continue
            }
            // Keep the full frame so no outline appears along the seam between displays.
            view.showRecordingArea(frame.offsetBy(dx: -display.minX, dy: -display.minY), animated: animated)
            if !window.isVisible { window.orderFrontRegardless() }
        }
        setSelectionFrame(frame)
    }

    fileprivate func contains(_ window: NSWindow) -> Bool {
        surfaces.contains { $0.window === window }
    }

    func update(area: CGRect) {
        guard let surface = surfaces.first else { return }
        surface.view.showRecordingArea(area)
        updateSelectionFrame(area, on: surface.display)
    }

    func setStopAction(_ action: (() -> Void)?) {
        stopPanel.setStopAction(action)
        if action != nil { positionStopPanel() }
    }

    private func updateSelectionFrame(_ area: CGRect, on display: CGDirectDisplayID) {
        let bounds = CGDisplayBounds(display)
        setSelectionFrame(area.offsetBy(dx: bounds.minX, dy: bounds.minY))
    }

    private func setSelectionFrame(_ frame: CGRect?) {
        guard selectionFrame != frame else { return }
        selectionFrame = frame
        positionStopPanel()
    }

    static func stopButtonFrame(for selection: CGRect, display: CGRect, screen: CGRect,
                                visibleScreen: CGRect) -> CGRect? {
        // Convert the usable AppKit screen area to the selection's Quartz coordinates.
        let visible = CGRect(x: display.minX + visibleScreen.minX - screen.minX,
                             y: display.minY + screen.maxY - visibleScreen.maxY,
                             width: visibleScreen.width, height: visibleScreen.height)
        let area = selection.intersection(visible)
        let side = RecordingStopPanel.side
        let inset: CGFloat = 6
        let minimum = side + 2 * inset
        let origin: CGPoint
        if area.width >= minimum, area.height >= minimum {
            origin = CGPoint(x: area.maxX - inset - side, y: area.minY + inset)
        } else {
            let target = selection.intersection(display)
            let usable = visible.insetBy(dx: inset, dy: inset)
            guard !target.isEmpty, usable.width >= side, usable.height >= side else { return nil }
            let x = min(max(usable.minX, target.maxX - side), usable.maxX - side)
            let y = min(max(usable.minY, target.minY), usable.maxY - side)
            let neighbors = [CGPoint(x: target.maxX + inset, y: y), CGPoint(x: target.minX - inset - side, y: y),
                             CGPoint(x: x, y: target.maxY + inset), CGPoint(x: x, y: target.minY - inset - side)]
            let size = CGSize(width: side, height: side)
            guard let adjacent = neighbors.first(where: { usable.contains(CGRect(origin: $0, size: size)) }) else { return nil }
            origin = adjacent
        }
        return CGRect(x: screen.minX + origin.x - display.minX,
                      y: screen.maxY - (origin.y - display.minY) - side,
                      width: side, height: side)
    }

    private func positionStopPanel() {
        guard let selectionFrame else { stopPanel.orderOut(nil); return }
        let anchor = CGPoint(x: selectionFrame.maxX - 1, y: selectionFrame.minY + 1)
        let placements = NSScreen.screens.compactMap { screen -> (bounds: CGRect, frame: CGRect)? in
            guard let display = screen.captureDisplayID, displays.contains(display) else { return nil }
            let bounds = CGDisplayBounds(display)
            guard let frame = Self.stopButtonFrame(for: selectionFrame, display: bounds, screen: screen.frame,
                                                   visibleScreen: screen.visibleFrame) else { return nil }
            return (bounds, frame)
        }
        guard let placement = placements.first(where: { $0.bounds.contains(anchor) }) ?? placements.first
        else { stopPanel.orderOut(nil); return }
        stopPanel.setFrame(placement.frame, display: false)
        // Order the clear panel before creating the capture filter so ScreenCaptureKit can exclude Kap2.
        if !stopPanel.isVisible { stopPanel.orderFrontRegardless() }
    }

    func close() {
        tracking?.cancel()
        tracking = nil
        setStopAction(nil)
        stopPanel.close()
        for (_, window, _) in surfaces { window.close() }
    }
}

@MainActor
private final class RecordingStopPanel: NSPanel {
    static let side: CGFloat = 28
    private var onStop: (() -> Void)?

    override var canBecomeKey: Bool { onStop != nil }

    init() {
        let rect = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let label = L10n.text("recording.stop")
        title = label
        setAccessibilityLabel(label)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isOpaque = false
        isReleasedWhenClosed = false
        backgroundColor = .clear

        let button = NSButton(frame: rect)
        button.isBordered = false
        button.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        button.contentTintColor = .white
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.wantsLayer = true
        button.layer?.cornerRadius = Self.side / 2
        button.layer?.backgroundColor = NSColor.systemRed.cgColor
        button.target = self
        button.action = #selector(stop)
        button.keyEquivalent = "\u{1b}"
        button.isHidden = true
        contentView = button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setStopAction(_ action: (() -> Void)?) {
        if onStop != nil, action == nil { orderOut(nil) }
        onStop = action
        ignoresMouseEvents = action == nil
        contentView?.isHidden = action == nil
    }

    @objc private func stop() {
        let action = onStop
        setStopAction(nil)
        action?()
    }
}

private struct WindowLocation {
    private let ids: CFArray
    private let owner: pid_t

    init?(id: CGWindowID, owner: pid_t) {
        // Quartz window ID arrays contain integer values rather than CFNumber objects.
        var idValue = UnsafeRawPointer(bitPattern: UInt(id))
        guard idValue != nil, let ids = CFArrayCreate(nil, &idValue, 1, nil) else { return nil }
        self.ids = ids
        self.owner = owner
    }

    func frame() -> CGRect? {
        guard let windows = CGWindowListCreateDescriptionFromArray(ids) as? [NSDictionary],
              let window = windows.first,
              window[kCGWindowOwnerPID as String] as? pid_t == owner,
              window[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              !frame.isEmpty else { return nil }
        return frame
    }
}

@MainActor
private func drawAreaMask(in bounds: CGRect, excluding area: CGRect, opacity: CGFloat) {
    let shading = NSBezierPath(rect: bounds)
    if !area.isEmpty { shading.appendRect(area) }
    shading.windingRule = .evenOdd
    NSColor.black.withAlphaComponent(opacity).setFill()
    shading.fill()
}

private enum AreaGuides: String, CaseIterable {
    case grid, crosshair, none

    var title: String {
        switch self {
        case .grid: L10n.text("area.guide.grid")
        case .crosshair: L10n.text("area.guide.crosshair")
        case .none: L10n.text("area.guide.none")
        }
    }

    var offsets: [CGFloat] {
        switch self {
        case .grid: [1.0 / 3, 2.0 / 3]
        case .crosshair: [0.5]
        case .none: []
        }
    }
}

private final class AreaControls: NSStackView {
    enum Field: Int, CaseIterable {
        case width, height, x, y

        var accessibilityTitle: String {
            switch self {
            case .width: L10n.text("area.width")
            case .height: L10n.text("area.height")
            case .x: L10n.text("area.x")
            case .y: L10n.text("area.y")
            }
        }
    }

    var onRatioChanged: (() -> Void)?
    var onGuidesChanged: (() -> Void)?
    var onEdit: ((Field, CGFloat) -> Void)?
    var onRecent: ((Int) -> Void)?
    private let ratios = NSPopUpButton()
    private let recent = NSPopUpButton(frame: .zero, pullsDown: true)
    private let guidePicker = NSPopUpButton()
    private let fields = Field.allCases.map { field in
        let input = NSTextField()
        input.tag = field.rawValue
        input.alignment = .right
        input.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        input.setAccessibilityLabel(field.accessibilityTitle)
        input.cell?.sendsActionOnEndEditing = true
        return input
    }
    private var values = ["", "", "", ""]
    private let aspectRatios: [CGFloat?] = [nil, 16.0 / 9, 4.0 / 3, 1, 9.0 / 16, 3.0 / 4]
    var ratio: CGFloat? { aspectRatios[max(0, ratios.indexOfSelectedItem)] }
    var guides: AreaGuides {
        guard let value = guidePicker.selectedItem?.representedObject as? String else { return .grid }
        return AreaGuides(rawValue: value) ?? .grid
    }

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        ratios.addItems(withTitles: [L10n.text("area.freeform"), "16:9", "4:3", "1:1", "9:16", "3:4"])
        ratios.setAccessibilityLabel(L10n.text("area.aspectRatio"))
        ratios.target = self
        ratios.action = #selector(ratioChanged)
        recent.addItem(withTitle: L10n.text("area.recent"))
        let presets = NSStackView(views: [ratios, recent])
        presets.distribution = .fillEqually
        presets.spacing = 10
        let divider = NSBox()
        divider.boxType = .separator
        let sizeLabel = NSTextField(labelWithString: L10n.text("common.size"))
        let positionLabel = NSTextField(labelWithString: L10n.text("area.position"))
        let guideLabel = NSTextField(labelWithString: L10n.text("area.guides"))
        for label in [sizeLabel, positionLabel, guideLabel] {
            label.widthAnchor.constraint(equalToConstant: 52).isActive = true
        }
        for guide in AreaGuides.allCases {
            guidePicker.addItem(withTitle: guide.title)
            guidePicker.lastItem?.representedObject = guide.rawValue
        }
        let savedGuides = AreaGuides(rawValue: SettingsStore.shared.current.areaSelectionGuides) ?? .grid
        guidePicker.selectItem(withTitle: savedGuides.title)
        guidePicker.setAccessibilityLabel(L10n.text("area.guides"))
        guidePicker.target = self
        guidePicker.action = #selector(guidesChanged)
        guidePicker.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let guideRow = NSStackView(views: [guideLabel, guidePicker])
        guideRow.distribution = .fill
        guideRow.alignment = .centerY
        guideRow.spacing = 8
        let sizeRow = row(sizeLabel, fields[0], "×", fields[1])
        let positionRow = row(positionLabel, fields[2], ",", fields[3])
        let sections: [NSView] = [presets, divider, sizeRow, positionRow, guideRow]
        for section in sections { addArrangedSubview(section) }
        for field in fields {
            field.target = self
            field.action = #selector(commit(_:))
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        NSLayoutConstraint.activate(sections.map { $0.widthAnchor.constraint(equalTo: widthAnchor) })
    }

    required init?(coder: NSCoder) { nil }

    func resetRatio() { ratios.selectItem(at: 0) }

    func setRecentTitles(_ titles: [String]) {
        recent.isEnabled = !titles.isEmpty
        for (index, title) in titles.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(pickRecent(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            recent.menu?.addItem(item)
        }
    }

    func update(area: CGRect, scale: CGFloat) {
        let active = AreaGeometry.isRecordable(area)
        let width = Int(area.width * scale) / 2 * 2
        let height = Int(area.height * scale) / 2 * 2
        values = active ? ["\(width)", "\(height)", "\(Int((area.minX * scale).rounded()))", "\(Int((area.minY * scale).rounded()))"]
            : ["", "", "", ""]
        for field in fields {
            field.isEnabled = active
            if field.currentEditor() == nil { field.stringValue = values[field.tag] }
        }
    }

    func cancelFieldEdit() -> Bool {
        guard let field = fields.first(where: { $0.currentEditor() != nil }) else { return false }
        field.abortEditing()
        field.stringValue = values[field.tag]
        return true
    }

    private func row(_ label: NSTextField, _ a: NSTextField, _ separator: String, _ b: NSTextField) -> NSStackView {
        let mark = NSTextField(labelWithString: separator)
        mark.alignment = .center
        let row = NSStackView(views: [label, a, mark, b])
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 8
        NSLayoutConstraint.activate([
            a.widthAnchor.constraint(equalTo: b.widthAnchor),
            mark.widthAnchor.constraint(equalToConstant: 14)
        ])
        return row
    }

    @objc private func ratioChanged() { onRatioChanged?() }
    @objc private func pickRecent(_ sender: NSMenuItem) { onRecent?(sender.tag) }

    @objc private func guidesChanged() {
        do {
            try SettingsStore.shared.update { $0.areaSelectionGuides = guides.rawValue }
        } catch {
            let saved = AreaGuides(rawValue: SettingsStore.shared.current.areaSelectionGuides) ?? .grid
            guidePicker.selectItem(withTitle: saved.title)
            AppOptions.shared.publish(issue: L10n.describe(error))
        }
        onGuidesChanged?()
    }

    @objc private func commit(_ sender: NSTextField) {
        guard let field = Field(rawValue: sender.tag) else { return }
        let input = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let number = Double(input), number.isFinite { onEdit?(field, CGFloat(number)) }
        sender.stringValue = values[sender.tag]
    }
}

private func pixelDimensions(_ rect: CGRect, scale: CGFloat) -> String {
    let width = Int(rect.width * scale) / 2 * 2
    let height = Int(rect.height * scale) / 2 * 2
    return "\(width) × \(height)"
}

private final class SelectionView: NSView {
    var onDragStarted: (() -> Void)?
    var onSelection: (() -> Void)?
    var onCancel: (() -> Void)?
    var ratio: CGFloat?
    var guides = AreaGuides.grid
    var allowsRegionEditing = true
    var highlight: CGRect?
    private(set) var selection = CGRect.zero
    private(set) var isDragging = false
    private var recordingMask: RecordingMaskView?
    private var drag: Drag?
    private enum Gesture { case draw, move, resize(AreaHandle) }
    private struct Drag {
        let origin: CGPoint
        let original: CGRect
        let gesture: Gesture
    }
    var pixelScale: CGFloat { window?.backingScaleFactor ?? 1 }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { recordingMask == nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        guard allowsRegionEditing, AreaGeometry.isRecordable(selection) else { return }
        addCursorRect(selection, cursor: .openHand)
        for handle in AreaHandle.allCases {
            addCursorRect(handleRect(handle).intersection(bounds), cursor: cursor(for: handle))
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if allowsRegionEditing {
            onDragStarted?()
            let point = convert(event.locationInWindow, from: nil)
            let handle = AreaGeometry.isRecordable(selection) ? nearestHandle(to: point) : nil
            let gesture: Gesture = if let handle { .resize(handle) }
                else if selection.contains(point) { .move }
                else { .draw }
            drag = Drag(origin: point, original: selection, gesture: gesture)
        }
        onSelection?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        isDragging = true
        selection = draggedSelection(with: event, drag: drag)
        onSelection?()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        let finalSelection = draggedSelection(with: event, drag: drag)
        selection = AreaGeometry.isRecordable(finalSelection) ? finalSelection : drag.original
        self.drag = nil
        isDragging = false
        onSelection?()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private func draggedSelection(with event: NSEvent, drag: Drag) -> CGRect {
        let point = convert(event.locationInWindow, from: nil)
        let delta = CGVector(dx: point.x - drag.origin.x, dy: point.y - drag.origin.y)
        let centered = event.modifierFlags.contains(.option)
        let lockRatio = event.modifierFlags.contains(.shift)
        switch drag.gesture {
        case .draw:
            return AreaGeometry.drawn(from: drag.origin, to: point, in: bounds,
                                      ratio: ratio ?? (lockRatio ? 4.0 / 3 : nil), centered: centered)
        case .move:
            return AreaGeometry.contained(drag.original.offsetBy(dx: delta.dx, dy: delta.dy), in: bounds)
        case let .resize(handle):
            let aspect = ratio ?? (lockRatio ? drag.original.width / drag.original.height : nil)
            return AreaGeometry.resized(drag.original, by: delta, from: handle, in: bounds,
                                        ratio: aspect, centered: centered)
        }
    }

    func applyRatio(_ ratio: CGFloat?) {
        guard let ratio, AreaGeometry.isRecordable(selection) else { return }
        let width = min(selection.width, selection.height * ratio)
        let minimum = max(AreaGeometry.minimumSide, AreaGeometry.minimumSide * ratio)
        edit(.width, to: max(width, minimum), ratio: ratio)
    }

    func edit(_ field: AreaControls.Field, to value: CGFloat, ratio: CGFloat?) {
        var rect = selection
        let minimum = AreaGeometry.minimumSide
        switch field {
        case .width:
            rect.size.width = min(bounds.width, max(minimum, value))
            if let ratio {
                rect.size.width = min(bounds.height * ratio, max(minimum * ratio, rect.width))
                rect.size.height = rect.width / ratio
            }
        case .height:
            rect.size.height = min(bounds.height, max(minimum, value))
            if let ratio {
                rect.size.height = min(bounds.width / ratio, max(minimum / ratio, rect.height))
                rect.size.width = rect.height * ratio
            }
        case .x: rect.origin.x = value
        case .y: rect.origin.y = value
        }
        restore(rect)
    }

    func restore(_ area: CGRect) {
        selection = AreaGeometry.contained(area, in: bounds)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    func cancelDrag() -> Bool {
        guard let drag else { return false }
        self.drag = nil
        isDragging = false
        restore(drag.original)
        return true
    }

    private func handleRect(_ handle: AreaHandle) -> CGRect {
        let point = handle.point(in: selection)
        return CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18)
    }

    private func nearestHandle(to point: CGPoint) -> AreaHandle? {
        AreaHandle.allCases.filter { handleRect($0).contains(point) }.min {
            let a = $0.point(in: selection)
            let b = $1.point(in: selection)
            return hypot(a.x - point.x, a.y - point.y) < hypot(b.x - point.x, b.y - point.y)
        }
    }

    private func cursor(for handle: AreaHandle) -> NSCursor {
        let position: NSCursor.FrameResizePosition = switch handle {
        case .topLeft: .topLeft
        case .top: .top
        case .topRight: .topRight
        case .right: .right
        case .bottomRight: .bottomRight
        case .bottom: .bottom
        case .bottomLeft: .bottomLeft
        case .left: .left
        }
        return .frameResize(position: position, directions: .all)
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    func showRecordingArea(_ area: CGRect, animated: Bool = false) {
        if let recordingMask {
            recordingMask.update(area: area)
            return
        }
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.18
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer?.add(fade, forKey: "recordingAppearance")
        }
        let mask = RecordingMaskView(frame: bounds, area: area)
        mask.autoresizingMask = [.width, .height]
        addSubview(mask)
        recordingMask = mask
        needsDisplay = true
        displayIfNeeded()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard recordingMask == nil else { return }
        let shown = highlight ?? selection
        drawAreaMask(in: bounds, excluding: shown, opacity: 0.38)

        if shown.isEmpty {
            if allowsRegionEditing && highlight == nil {
                drawPill(L10n.text("area.selectHint"), centerX: bounds.midX, top: 44)
            }
        } else if highlight == nil {
            drawArea(shown)
        } else {
            let outline = shown.insetBy(dx: 0.5, dy: 0.5)
            guard outline.width > 0, outline.height > 0 else { return }
            let radius = min(8, outline.width / 2, outline.height / 2)
            let border = NSBezierPath(roundedRect: outline, xRadius: radius, yRadius: radius)
            NSColor.white.withAlphaComponent(0.9).setStroke()
            border.lineWidth = 1
            border.stroke()

        }
    }

    private func drawArea(_ rect: CGRect) {
        // Fully transparent window pixels pass mouse events to the window underneath.
        NSColor.black.withAlphaComponent(0.02).setFill()
        NSBezierPath(rect: rect).fill()

        let outline = NSBezierPath(rect: rect)
        NSColor.white.withAlphaComponent(0.85).setStroke()
        outline.lineWidth = 2
        outline.stroke()
        outline.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.black.withAlphaComponent(0.52).setStroke()
        outline.lineWidth = 1
        outline.stroke()

        guard AreaGeometry.isRecordable(rect) else { return }
        drawGuides(in: rect)

        let corners = NSBezierPath()
        let length = min(18, rect.width / 4, rect.height / 4)
        for handle in [AreaHandle.topLeft, .topRight, .bottomRight, .bottomLeft] {
            let point = handle.point(in: rect)
            corners.move(to: CGPoint(x: point.x - handle.horizontal * length, y: point.y))
            corners.line(to: point)
            corners.line(to: CGPoint(x: point.x, y: point.y - handle.vertical * length))
        }
        NSColor.white.setStroke()
        corners.lineWidth = 3
        corners.lineCapStyle = .round
        corners.stroke()
        for handle in AreaHandle.allCases {
            let point = handle.point(in: rect)
            let knob = NSBezierPath(ovalIn: CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9))
            NSColor.white.setFill()
            knob.fill()
            NSColor.black.withAlphaComponent(0.48).setStroke()
            knob.lineWidth = 1
            knob.stroke()
        }
        drawSize(of: rect)
    }

    private func drawGuides(in rect: CGRect) {
        let offsets = guides.offsets
        guard !offsets.isEmpty else { return }
        let lines = NSBezierPath()
        for offset in offsets {
            let x = rect.minX + rect.width * offset
            let y = rect.minY + rect.height * offset
            lines.move(to: CGPoint(x: x, y: rect.minY))
            lines.line(to: CGPoint(x: x, y: rect.maxY))
            lines.move(to: CGPoint(x: rect.minX, y: y))
            lines.line(to: CGPoint(x: rect.maxX, y: y))
        }
        NSColor.white.withAlphaComponent(0.56).setStroke()
        lines.lineWidth = 1.5
        lines.stroke()
        NSColor.black.withAlphaComponent(0.46).setStroke()
        lines.lineWidth = 1
        lines.setLineDash([3, 3], count: 2, phase: 0)
        lines.stroke()
    }

    private func drawSize(of rect: CGRect) {
        let value = NSAttributedString(string: pixelDimensions(rect, scale: pixelScale), attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        ])
        let size = value.size()
        let width = size.width + 16
        let height = size.height + 8
        let top = rect.height > height + 16 ? rect.minY + 8 : rect.maxY + 8
        let x = min(rect.minX + 8, bounds.maxX - width - 4)
        let y = min(top, bounds.maxY - height - 4)
        let badge = CGRect(x: max(bounds.minX + 4, x), y: max(bounds.minY + 4, y), width: width, height: height)
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5).fill()
        value.draw(at: CGPoint(x: badge.minX + 8, y: badge.minY + 4))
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

private final class RecordingMaskView: NSView {
    private let shades = (0..<4).map { _ in NSView() }
    private let outline = NSView()
    private var area: CGRect

    override var isFlipped: Bool { true }

    init(frame: CGRect, area: CGRect) {
        self.area = area
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        for shade in shades {
            shade.wantsLayer = true
            shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.10).cgColor
            addSubview(shade)
        }
        outline.wantsLayer = true
        outline.layer?.borderWidth = 1
        outline.layer?.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        addSubview(outline)
        layoutMask()
    }

    required init?(coder: NSCoder) { nil }

    func update(area: CGRect) {
        guard self.area != area else { return }
        self.area = area
        layoutMask()
    }

    override func layout() {
        super.layout()
        layoutMask()
    }

    private func layoutMask() {
        let intersection = bounds.intersection(area)
        let hole = intersection.isEmpty ? .zero : intersection
        // Move the four shaded pieces with the window without redrawing a display-sized view.
        shades[0].frame = CGRect(x: 0, y: 0, width: bounds.width, height: hole.minY)
        shades[1].frame = CGRect(x: 0, y: hole.minY, width: hole.minX, height: hole.height)
        shades[2].frame = CGRect(x: hole.maxX, y: hole.minY, width: bounds.width - hole.maxX, height: hole.height)
        shades[3].frame = CGRect(x: 0, y: hole.maxY, width: bounds.width, height: bounds.height - hole.maxY)
        // Keep the border outside the highlighted content.
        outline.frame = area.insetBy(dx: -1, dy: -1)
    }
}
