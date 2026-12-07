import AppKit
@preconcurrency import ApplicationServices

enum RecordingPermission: String {
    case screen = "ScreenCapture"
    case accessibility = "Accessibility"

    static let pendingScreenKey = "resumeScreenRecordingAfterPermission"

    var paneName: String {
        switch self {
        case .screen: L10n.text("permissions.screenPane")
        case .accessibility: L10n.text("permissions.accessibilityName")
        }
    }

    var heading: String {
        switch self {
        case .screen: L10n.text("permissions.screenTitle")
        case .accessibility: L10n.text("permissions.accessibilityTitle")
        }
    }

    var name: String {
        switch self {
        case .screen: L10n.text("permissions.screenName")
        case .accessibility: L10n.text("permissions.accessibilityName")
        }
    }

    var isGranted: Bool {
        switch self {
        case .screen: CGPreflightScreenCaptureAccess()
        case .accessibility: AXIsProcessTrusted()
        }
    }

    func rememberScreenRequest() {
        if self == .screen { UserDefaults.standard.set(true, forKey: Self.pendingScreenKey) }
    }

    func clearScreenRequest() {
        if self == .screen { UserDefaults.standard.removeObject(forKey: Self.pendingScreenKey) }
    }
}

@MainActor
private final class PermissionRequestRow: Kap2SurfaceStack {
    let allow = Kap2ActionButton(title: L10n.text("permissions.allow"), target: nil, action: nil)
    private let outline = CAShapeLayer()
    private let complete: Bool
    private var detached = false

    init(_ permission: RecordingPermission, complete: Bool = false) {
        self.complete = complete
        super.init(frame: .zero)
        let symbol = permission == .screen ? "record.circle" : "accessibility"
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .medium))
        icon.contentTintColor = .controlAccentColor
        icon.setAccessibilityElement(false)
        let name = NSTextField(labelWithString: permission.name)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        let purpose = NSTextField(labelWithString: permission == .screen
                                  ? L10n.text("permissions.screenPurpose")
                                  : L10n.text("permissions.accessibilityPurpose"))
        purpose.font = .systemFont(ofSize: 11)
        purpose.textColor = .secondaryLabelColor
        purpose.lineBreakMode = .byTruncatingTail
        let labels = NSStackView(views: [name, purpose])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3

        let buttonHeight: CGFloat = 28
        allow.isBordered = false
        allow.wantsLayer = true
        allow.layer?.backgroundColor = NSColor(srgbRed: 0, green: 122.0 / 255.0, blue: 1, alpha: 1).cgColor
        allow.layer?.cornerRadius = buttonHeight / 2
        allow.heightAnchor.constraint(equalToConstant: buttonHeight).isActive = true
        allow.attributedTitle = NSAttributedString(string: allow.title, attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold)
        ])
        allow.setAccessibilityLabel(L10n.text("permissions.allowNamed", ["permission": permission.name]))
        let done = NSTextField(labelWithString: L10n.text("permissions.done"))
        done.textColor = .secondaryLabelColor
        done.font = .systemFont(ofSize: 12, weight: .medium)
        done.alignment = .center
        let action: NSView = complete ? done : allow

        orientation = .horizontal
        distribution = .gravityAreas
        alignment = .centerY
        spacing = 9
        edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        addView(icon, in: .leading)
        addView(labels, in: .leading)
        addView(action, in: .trailing)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 55),
            icon.widthAnchor.constraint(equalToConstant: 28),
            icon.heightAnchor.constraint(equalToConstant: 28),
            action.widthAnchor.constraint(equalToConstant: 72)
        ])
        outline.fillColor = nil
        outline.lineWidth = 1
        outline.lineDashPattern = [3, 4]
        setDetached(false)
        layer?.addSublayer(outline)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        outline.frame = bounds
        outline.path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                             cornerWidth: 14, cornerHeight: 14, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateOutline()
    }

    func setDetached(_ detached: Bool) {
        self.detached = detached
        style(cornerRadius: 14, showsBorder: !detached)
        updateOutline()
        outline.isHidden = !detached
        allow.isEnabled = !detached && !complete
        for view in views { view.alphaValue = detached ? 0 : 1 }
    }

    private func updateOutline() {
        outline.strokeColor = NSColor.separatorColor.cgColor
        if detached { layer?.backgroundColor = nil }
    }
}

@MainActor
private final class PermissionDragCard: Kap2SurfaceStack, NSDraggingSource {
    private let appURL: URL
    private let appIcon: NSImage
    let icon: NSImageView
    private var pickupPoint: NSPoint?
    private(set) var isDragging = false
    var onDrop: ((NSPoint, NSDragOperation) -> Bool)?

    init(appURL: URL) {
        self.appURL = appURL
        let appIcon = NSApp.applicationIconImage ?? NSImage()
        self.appIcon = appIcon

        let icon = NSImageView(image: appIcon)
        self.icon = icon
        icon.imageScaling = .scaleProportionallyUpOrDown
        let name = NSTextField(labelWithString: "Kap2")
        name.font = .systemFont(ofSize: 13, weight: .semibold)

        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 8
        edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 10)
        for view in [icon, name] { addArrangedSubview(view) }
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 26),
            icon.heightAnchor.constraint(equalToConstant: 26)
        ])
        style(cornerRadius: 11)
        toolTip = L10n.text("permissions.dragLabel")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.text("permissions.dragLabel"))
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isHiddenOrHasHiddenAncestor || !frame.contains(point) ? nil : self
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with event: NSEvent) {
        pickupPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isDragging else { return }
        isDragging = true
        let preview = dragPreview()
        let pointer = convert(event.locationInWindow, from: nil)
        let offset = pickupPoint?.x ?? pointer.x
        let x = pointer.x - min(max(0, offset - edgeInsets.left), preview.size.width - 10)
        let frame = CGRect(origin: CGPoint(x: x, y: pointer.y - preview.size.height / 2), size: preview.size)
        for view in arrangedSubviews { view.alphaValue = 0 }
        let item = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        item.setDraggingFrame(frame, contents: preview)
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func dragPreview() -> NSImage {
        let title = NSAttributedString(string: "Kap2", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: effectiveAppearance.kap2IsDark ? NSColor.white : NSColor.black
        ])
        let size = NSSize(width: ceil(title.size().width) + 34, height: 26)
        return NSImage(size: size, flipped: false) { [appIcon] _ in
            appIcon.draw(in: CGRect(x: 0, y: 0, width: 26, height: 26))
            title.draw(at: CGPoint(x: 34, y: (26 - title.size().height) / 2))
            return true
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
        pickupPoint = nil
        if onDrop?(screenPoint, operation) != true { restoreContents() }
    }

    func restoreContents() {
        for view in arrangedSubviews { view.alphaValue = 1 }
    }
}

@MainActor
private final class PermissionGuideBackButton: Kap2ActionButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
}

@MainActor
private final class PermissionSettingsGuide: Kap2SurfaceStack {
    enum Direction: Equatable {
        case up, left, right
    }

    static let outerInset: CGFloat = 12
    private static let backDiameter: CGFloat = 28
    private static let backSpacing: CGFloat = 10
    private static let arrowSide: CGFloat = 36
    private static let arrowHalfLength: CGFloat = 15
    private static let arrowAnimationKey = "pointToPermissionList"
    static let rowInset = outerInset + backDiameter + backSpacing
    let card: PermissionDragCard
    let back: NSButton = PermissionGuideBackButton()
    private let permission: RecordingPermission
    private var pointerTracking: NSTrackingArea?
    private let arrowSlot = NSView()
    private let arrow = CAShapeLayer()
    private let prompt = NSTextField(wrappingLabelWithString: "")
    private var direction: Direction?

    init(card: PermissionDragCard, permission: RecordingPermission) {
        self.card = card
        self.permission = permission
        super.init(frame: .zero)
        let indent = NSView()
        let destination = NSStackView(views: [indent, arrowSlot, prompt])
        destination.alignment = .centerY
        destination.spacing = 8
        back.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: L10n.text("permissions.backButton"))?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        back.imagePosition = .imageOnly
        back.contentTintColor = .labelColor
        back.isBordered = false
        back.wantsLayer = true
        back.layer?.cornerRadius = Self.backDiameter / 2
        updateBackSurface()
        back.toolTip = L10n.text("permissions.backHelp")
        DesktopShortcut.escape.bind(back)
        back.setAccessibilityLabel(L10n.text("permissions.backLabel"))
        let source = NSStackView(views: [back, card])
        source.alignment = .centerY
        source.spacing = Self.backSpacing

        orientation = .vertical
        alignment = .leading
        spacing = 7
        let inset = Self.outerInset
        edgeInsets = NSEdgeInsets(top: 8, left: inset, bottom: inset, right: inset)
        style(cornerRadius: 19, floating: true, showsBorder: false)
        for view in [destination, source] { addArrangedSubview(view) }
        NSLayoutConstraint.activate([
            arrowSlot.centerXAnchor.constraint(equalTo: card.icon.centerXAnchor),
            arrowSlot.widthAnchor.constraint(equalToConstant: Self.arrowSide),
            arrowSlot.heightAnchor.constraint(equalToConstant: Self.arrowSide),
            back.widthAnchor.constraint(equalToConstant: Self.backDiameter),
            back.heightAnchor.constraint(equalToConstant: Self.backDiameter),
            destination.widthAnchor.constraint(equalTo: widthAnchor, constant: -2 * inset),
            source.widthAnchor.constraint(equalTo: destination.widthAnchor)
        ])
        point(.up)
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        pointerTracking = nil
        let rect = cursorHitRect
        guard !rect.isEmpty else { return }
        // This guide floats above System Settings while Kap2 is inactive.
        let area = NSTrackingArea(rect: rect, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerTracking = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        let location = event.locationInWindow
        guard !card.isDragging, cursorHitRect.contains(convert(location, from: nil)) else { return }
        let cursor: NSCursor = if !card.isHiddenOrHasHiddenAncestor,
                                  card.cursorHitRect.contains(card.convert(location, from: nil)) {
            .openHand
        } else if back.isEnabled, !back.isHiddenOrHasHiddenAncestor,
                  back.cursorHitRect.contains(back.convert(location, from: nil)) {
            .pointingHand
        } else {
            .arrow
        }
        cursor.set()
    }

    func installArrow(in root: NSView) {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.wantsLayer = true
        view.clipsToBounds = false
        view.setAccessibilityElement(false)
        root.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: arrowSlot.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: arrowSlot.centerYAnchor),
            view.widthAnchor.constraint(equalTo: arrowSlot.widthAnchor),
            view.heightAnchor.constraint(equalTo: arrowSlot.heightAnchor)
        ])

        let center = Self.arrowSide / 2
        arrow.bounds = CGRect(x: -center, y: -center, width: Self.arrowSide, height: Self.arrowSide)
        arrow.position = CGPoint(x: center, y: center)
        arrow.fillColor = NSColor(srgbRed: 0, green: 122.0 / 255.0, blue: 1, alpha: 1).cgColor
        arrow.strokeColor = NSColor.white.cgColor
        arrow.lineWidth = 2
        arrow.lineJoin = .round
        arrow.shadowColor = NSColor.black.cgColor
        arrow.shadowOpacity = 0.24
        arrow.shadowOffset = CGSize(width: 0, height: -1.5)
        arrow.shadowRadius = 2.5
        view.layer?.addSublayer(arrow)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackSurface()
    }

    private func updateBackSurface() {
        let color: NSColor = effectiveAppearance.kap2IsDark ? .white : .black
        back.layer?.backgroundColor = color.withAlphaComponent(0.09).cgColor
    }

    func showOpeningSettings() {
        direction = nil
        arrow.isHidden = true
        setArrowAnimating(false)
        prompt.attributedStringValue = NSAttributedString(string: L10n.text("permissions.opening"), attributes: [
            .font: NSFont.systemFont(ofSize: 13)
        ])
    }

    func point(_ direction: Direction) {
        guard self.direction != direction else { return }
        self.direction = direction
        arrow.removeAnimation(forKey: Self.arrowAnimationKey)
        let path = Self.arrowOutline(pointing: direction)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arrow.path = path
        arrow.shadowPath = path
        arrow.isHidden = false
        CATransaction.commit()
        let message = switch direction {
        case .up: L10n.text("permissions.drag.above", ["permission": permission.name])
        case .left: L10n.text("permissions.drag.left")
        case .right: L10n.text("permissions.drag.right")
        }
        let styled = NSMutableAttributedString(string: message, attributes: [
            .font: NSFont.systemFont(ofSize: 13)
        ])
        let appName = (message as NSString).range(of: "Kap2")
        if appName.location != NSNotFound {
            styled.addAttribute(.font, value: NSFont.systemFont(ofSize: 13, weight: .semibold), range: appName)
        }
        prompt.attributedStringValue = styled
    }

    private static func arrowOutline(pointing direction: Direction) -> CGPath {
        let halfLength = Self.arrowHalfLength
        let outline = CGMutablePath()
        outline.move(to: CGPoint(x: 0, y: halfLength))
        outline.addLine(to: CGPoint(x: 14, y: 0))
        outline.addLine(to: CGPoint(x: 5.5, y: 0))
        outline.addLine(to: CGPoint(x: 5.5, y: -halfLength + 3))
        outline.addQuadCurve(to: CGPoint(x: 2.5, y: -halfLength), control: CGPoint(x: 5.5, y: -halfLength))
        outline.addLine(to: CGPoint(x: -2.5, y: -halfLength))
        outline.addQuadCurve(to: CGPoint(x: -5.5, y: -halfLength + 3), control: CGPoint(x: -5.5, y: -halfLength))
        outline.addLine(to: CGPoint(x: -5.5, y: 0))
        outline.addLine(to: CGPoint(x: -14, y: 0))
        outline.closeSubpath()
        let angle: CGFloat = switch direction {
        case .up: 0
        case .left: .pi / 2
        case .right: -.pi / 2
        }
        var rotation = CGAffineTransform(rotationAngle: angle)
        return outline.copy(using: &rotation) ?? outline
    }

    func setArrowAnimating(_ visible: Bool) {
        let key = Self.arrowAnimationKey
        guard visible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            arrow.removeAnimation(forKey: key)
            return
        }
        guard let direction, arrow.animation(forKey: key) == nil else { return }

        func stretch(length: CGFloat, breadth: CGFloat) -> CATransform3D {
            // Keep the bottom of the arrow in place as its tip stretches toward the list.
            let amount = direction == .up ? length : min(length, 1.32)
            let distance = Self.arrowHalfLength * (amount - 1)
            switch direction {
            case .up:
                return CATransform3DScale(CATransform3DMakeTranslation(0, distance, 0), breadth, amount, 1)
            case .left:
                return CATransform3DScale(CATransform3DMakeTranslation(-distance, 0, 0), amount, breadth, 1)
            case .right:
                return CATransform3DScale(CATransform3DMakeTranslation(distance, 0, 0), amount, breadth, 1)
            }
        }

        let bounce = CAKeyframeAnimation(keyPath: "transform")
        bounce.values = [
            CATransform3DIdentity, stretch(length: 1.76, breadth: 1.17), stretch(length: 0.87, breadth: 0.94),
            stretch(length: 1.03, breadth: 1.01), CATransform3DIdentity, CATransform3DIdentity
        ]
        let cycleDuration = 3.0
        let motionFraction = 0.68 / cycleDuration
        bounce.keyTimes = [0, 0.34, 0.73, 0.89, 1].map { NSNumber(value: $0 * motionFraction) } + [1]
        bounce.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 5)
        bounce.duration = cycleDuration
        bounce.repeatCount = .infinity
        arrow.add(bounce, forKey: key)
    }
}

@MainActor
private final class PermissionGuidePanel: NSPanel {
    static let arrowHeadroom: CGFloat = 16
    override var canBecomeKey: Bool { true }

    init(content: PermissionSettingsGuide, title: String) {
        let height = ceil(content.fittingSize.height)
        let frame = CGRect(x: 0, y: 0, width: 300, height: height + Self.arrowHeadroom)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.title = title
        setAccessibilityLabel(title)
        let root = NSView(frame: frame)
        root.wantsLayer = true
        root.clipsToBounds = false
        content.frame = CGRect(x: 0, y: 0, width: frame.width, height: height)
        content.autoresizingMask = [.width, .height]
        root.addSubview(content)
        contentView = root
        initialFirstResponder = content.back
        defaultButtonCell = content.back.cell as? NSButtonCell
        content.installArrow(in: root)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }
}

@MainActor
final class PermissionHelpPanel: NSPanel {
    enum Choice: Int {
        case dismiss
        case openSettings
        case continueWithoutMicrophone
        case back
    }

    private enum Stage {
        case instructions, openingSettings, guiding, handedOff
    }

    private let recordingPermission: RecordingPermission?
    private let detail: NSTextField
    private let requestRow: PermissionRequestRow?
    private let settingsGuide: PermissionSettingsGuide?
    private let guideWindow: PermissionGuidePanel?
    private var stage = Stage.instructions
    private var openingSettings: Task<Void, Never>?
    private var guideFrame: CGRect?
    private var attachmentAnimationEnds = ContinuousClock.now
    private var dropArea: CGRect?
    private var measuredWindow: PermissionSettingsWindow?
    private var listInWindow: CGRect?
    private var listWaitUntil = ContinuousClock.now
    private var nextMeasurement = ContinuousClock.now
    private var measuring: Task<Void, Never>?

    override var canBecomeKey: Bool { true }

    init(heading: String, explanation: String, canContinueWithoutMicrophone: Bool,
         recordingPermission: RecordingPermission? = nil) {
        self.recordingPermission = recordingPermission
        let appURL = Bundle.main.bundleURL
        let width: CGFloat = recordingPermission == nil ? 324 : 480
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        let iconSize: CGFloat = recordingPermission == nil ? 64 : 52
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: iconSize),
            icon.heightAnchor.constraint(equalToConstant: iconSize)
        ])
        let settings: NSButton
        if let recordingPermission, appURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
            let row = PermissionRequestRow(recordingPermission)
            requestRow = row
            settings = row.allow
            let guide = PermissionSettingsGuide(card: PermissionDragCard(appURL: appURL), permission: recordingPermission)
            settingsGuide = guide
            guideWindow = PermissionGuidePanel(content: guide, title: L10n.text("permissions.guideTitle", ["permission": recordingPermission.name]))
        } else {
            settings = Kap2ActionButton(title: L10n.text("permissions.openSettings"), target: nil, action: nil)
            requestRow = nil
            settingsGuide = nil
            guideWindow = nil
        }

        let headingLabel = NSTextField(wrappingLabelWithString: heading)
        headingLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        headingLabel.alignment = .center

        let detail = NSTextField(wrappingLabelWithString: explanation)
        self.detail = detail
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center

        settings.tag = Choice.openSettings.rawValue
        DesktopShortcut.accept.bind(settings)
        let dismiss = Kap2ActionButton(title: canContinueWithoutMicrophone ? L10n.text("common.cancel") : L10n.text("common.later"), target: nil, action: nil)
        dismiss.tag = Choice.dismiss.rawValue
        DesktopShortcut.escape.bind(dismiss)
        var buttons = requestRow == nil ? [settings] : []
        if canContinueWithoutMicrophone {
            let withoutMic = Kap2ActionButton(title: L10n.text("permissions.continueWithoutMic"), target: nil, action: nil)
            withoutMic.tag = Choice.continueWithoutMicrophone.rawValue
            buttons.append(withoutMic)
        }
        buttons.append(dismiss)

        let actions = NSStackView(views: buttons)
        actions.orientation = .vertical
        actions.alignment = .centerX
        actions.spacing = 6
        var rows: [NSView] = []
        if let recordingPermission, let requestRow {
            let other: RecordingPermission = recordingPermission == .screen ? .accessibility : .screen
            if other.isGranted { rows.append(PermissionRequestRow(other, complete: true)) }
            rows.append(requestRow)
        }
        let views: [NSView] = [icon, headingLabel, detail] + rows + [actions]
        let content = Kap2SurfaceStack(views: views)
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 8
        content.setCustomSpacing(12, after: icon)
        content.setCustomSpacing(16, after: detail)
        let inset: CGFloat = 24
        content.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        content.style(cornerRadius: 24, floating: true, showsBorder: false)

        let innerWidth = width - 2 * inset
        for button in buttons {
            button.bezelStyle = .rounded
            button.controlSize = .large
        }
        let fullWidthViews: [NSView] = [headingLabel, detail, actions] + rows
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: width)
        ] + fullWidthViews.map {
            $0.widthAnchor.constraint(equalToConstant: innerWidth)
        } + buttons.map { $0.widthAnchor.constraint(equalTo: actions.widthAnchor) })

        let height = ceil(content.fittingSize.height)
        super.init(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                   styleMask: recordingPermission == nil ? .borderless : [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = heading
        setAccessibilityLabel(heading)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        if recordingPermission != nil {
            level = .floating
            hidesOnDeactivate = false
            isMovableByWindowBackground = true
        }
        contentView = content
        defaultButtonCell = settings.cell as? NSButtonCell
        initialFirstResponder = settings
        let focusOrder = [settings] + buttons.filter { $0 !== settings }
        for (index, button) in focusOrder.enumerated() { button.nextKeyView = focusOrder[(index + 1) % focusOrder.count] }
        for button in requestRow == nil ? buttons : buttons + [settings] {
            button.target = self
            button.action = #selector(choose(_:))
        }
        settingsGuide?.back.tag = Choice.back.rawValue
        settingsGuide?.back.target = self
        settingsGuide?.back.action = #selector(choose(_:))
        settingsGuide?.card.onDrop = { [weak self] point, operation in
            self?.finishDrop(at: point, operation: operation) ?? false
        }
    }

    required init?(coder: NSCoder) { nil }

    func present() -> Choice {
        showCentered()
        defer { orderOut(nil) }
        let response = NSApp.runModal(for: self)
        return Choice(rawValue: response.rawValue) ?? .dismiss
    }

    static func requestAccess(to permission: RecordingPermission) async -> Bool {
        guard !Task.isCancelled else { return false }
        if permission.isGranted { return true }
        let explanation = switch permission {
        case .screen: L10n.text("permissions.screenExplanation")
        case .accessibility: L10n.text("permissions.accessibilityExplanation")
        }
        let panel = PermissionHelpPanel(heading: permission.heading, explanation: explanation,
                                        canContinueWithoutMicrophone: false, recordingPermission: permission)
        return await panel.waitForAccess(to: permission)
    }

    private func waitForAccess(to permission: RecordingPermission) async -> Bool {
        showCentered()
        defer {
            openingSettings?.cancel()
            measuring?.cancel()
            hideSettingsGuide()
            orderOut(nil)
        }
        var nextCheck = ContinuousClock.now
        while isVisible {
            guard !Task.isCancelled else { return false }
            if ContinuousClock.now >= nextCheck {
                if permission.isGranted {
                    permission.clearScreenRequest()
                    return true
                }
                nextCheck = .now.advanced(by: .milliseconds(250))
            }
            if stage != .instructions { followSystemSettings() }
            let moving = stage == .guiding && NSEvent.pressedMouseButtons & 1 == 1
            try? await Task.sleep(for: .milliseconds(moving ? 32 : 120))
        }
        return false
    }

    private func showCentered() {
        NSApp.activate(ignoringOtherApps: true)
        center()
        makeKeyAndOrderFront(nil)
    }

    @objc private func choose(_ sender: NSButton) {
        guard let permission = recordingPermission else {
            NSApp.stopModal(withCode: NSApplication.ModalResponse(rawValue: sender.tag))
            return
        }
        if sender.tag == Choice.openSettings.rawValue {
            openSettings(for: permission)
        } else if sender.tag == Choice.back.rawValue {
            permission.clearScreenRequest()
            restoreInstructions(activate: true)
        } else {
            permission.clearScreenRequest()
            orderOut(nil)
        }
    }

    private func openSettings(for permission: RecordingPermission) {
        guard openingSettings == nil else { return }
        let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_\(permission.rawValue)"
        guard let url = URL(string: address) else { return }
        permission.rememberScreenRequest()
        if let requestRow, let guide = settingsGuide, let guideWindow {
            stage = .openingSettings
            level = .normal
            requestRow.setDetached(true)
            guide.showOpeningSettings()
            contentView?.layoutSubtreeIfNeeded()
            let row = convertToScreen(requestRow.convert(requestRow.bounds, to: nil))
            let available = screen?.visibleFrame.insetBy(dx: 8, dy: 8) ?? frame
            let width = min(frame.width, available.width)
            let height = ceil(guide.fittingSize.height) + PermissionGuidePanel.arrowHeadroom
            let x = min(max(row.minX - PermissionSettingsGuide.rowInset, available.minX), available.maxX - width)
            let y = min(max(row.midY - height / 2, available.minY), available.maxY - height)
            guideWindow.setFrame(CGRect(x: x, y: y, width: width, height: height), display: true)
            guideWindow.orderFrontRegardless()
        } else {
            detail.stringValue = L10n.text("permissions.enableInSettings", ["pane": permission.paneName])
            resizeToFit()
        }

        openingSettings = Task { [weak self] in
            let opened = (try? await NSWorkspace.shared.open(url, configuration: .init())) != nil
            guard !Task.isCancelled, let self, self.isVisible else { return }
            self.openingSettings = nil
            guard !opened else { return }
            permission.clearScreenRequest()
            self.restoreInstructions(activate: true)
            self.detail.stringValue = L10n.text("permissions.settingsPath", ["pane": permission.paneName])
            self.resizeToFit()
        }
    }

    private func resizeToFit() {
        guard let contentView else { return }
        let size = contentView.fittingSize
        setContentSize(NSSize(width: ceil(size.width), height: ceil(size.height)))
    }

    private func restoreInstructions(activate: Bool) {
        stage = .instructions
        openingSettings?.cancel()
        openingSettings = nil
        measuring?.cancel()
        measuring = nil
        nextMeasurement = .now
        guideFrame = nil
        attachmentAnimationEnds = .now
        dropArea = nil
        measuredWindow = nil
        listInWindow = nil
        hideSettingsGuide()
        settingsGuide?.card.restoreContents()
        requestRow?.setDetached(false)
        level = .floating
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            makeKeyAndOrderFront(nil)
            makeFirstResponder(initialFirstResponder)
        }
    }

    private func finishDrop(at point: NSPoint, operation: NSDragOperation) -> Bool {
        guard operation.contains(.copy), dropArea?.contains(point) == true else { return false }
        stage = .handedOff
        hideSettingsGuide()
        return true
    }

    private func hideSettingsGuide() {
        settingsGuide?.setArrowAnimating(false)
        guideWindow?.orderOut(nil)
    }

    private func followSystemSettings() {
        guard let guideWindow, let guide = settingsGuide, !guide.card.isDragging else { return }
        let settingsInFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == PermissionSettingsWindow.bundleID
        guard settingsInFront, let settings = PermissionSettingsWindow.current(), let primary = NSScreen.screens.first else {
            // A foreground System Settings process can exist before its window is ready.
            guard stage != .openingSettings else { return }
            hideSettingsGuide()
            if NSApp.isActive || settingsInFront {
                restoreInstructions(activate: false)
            }
            return
        }

        guard stage != .handedOff else { return }
        if measuredWindow == nil { listWaitUntil = .now.advanced(by: .milliseconds(300)) }
        if measuredWindow?.id != settings.id || measuredWindow?.bounds.size != settings.bounds.size {
            listInWindow = nil
            nextMeasurement = .now
        }
        measuredWindow = settings
        refreshList(in: settings)
        if stage == .openingSettings, measuring != nil, ContinuousClock.now < listWaitUntil { return }
        guard ContinuousClock.now >= attachmentAnimationEnds else { return }
        stage = .guiding

        let window = settings.onScreen(settings.bounds, relativeTo: primary.frame.maxY)
        let measured = listInWindow.map {
            settings.onScreen($0.offsetBy(dx: settings.bounds.minX, dy: settings.bounds.minY),
                              relativeTo: primary.frame.maxY)
        }
        let pane = CGPoint(x: window.minX + window.width * 0.67, y: window.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(pane) } ?? primary
        var available = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        available.size.height -= PermissionGuidePanel.arrowHeadroom
        let placement = Self.placement(height: ceil(guide.fittingSize.height), window: window, list: measured,
                                       in: available)
        dropArea = placement.dropArea
        guide.point(placement.direction)
        let frame = CGRect(x: placement.frame.minX, y: placement.frame.minY, width: placement.frame.width,
                           height: placement.frame.height + PermissionGuidePanel.arrowHeadroom)
        if guideFrame != frame || guideWindow.frame.integral != frame.integral {
            if guideFrame == nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                attachmentAnimationEnds = .now.advanced(by: .milliseconds(240))
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.22
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    guideWindow.animator().setFrame(frame, display: true)
                }
            } else {
                guideWindow.setFrame(frame, display: true)
            }
            guideFrame = frame
        }
        if !guideWindow.isVisible { guideWindow.orderFrontRegardless() }
        guide.setArrowAnimating(ContinuousClock.now >= attachmentAnimationEnds)
    }

    private func refreshList(in settings: PermissionSettingsWindow) {
        guard ContinuousClock.now >= nextMeasurement, measuring == nil, AXIsProcessTrusted() else {
            return
        }
        nextMeasurement = .now.advanced(by: .milliseconds(350))

        measuring = Task { [weak self] in
            let measurement = Task.detached(priority: .userInitiated) { settings.listBounds() }
            let list = await withTaskCancellationHandler {
                await measurement.value
            } onCancel: {
                measurement.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            self.measuring = nil
            guard self.stage == .openingSettings || self.stage == .guiding, self.measuredWindow?.id == settings.id,
                  self.measuredWindow?.bounds.size == settings.bounds.size else { return }
            // A newer translation can reuse the list location from the earlier frame.
            if let list {
                self.listInWindow = list.offsetBy(dx: -settings.bounds.minX, dy: -settings.bounds.minY)
            } else if self.measuredWindow?.bounds == settings.bounds {
                self.listInWindow = nil
            }
        }
    }

    private static func placement(height: CGFloat, window: CGRect, list: CGRect?, in available: CGRect)
        -> (frame: CGRect, dropArea: CGRect, direction: PermissionSettingsGuide.Direction) {
        let sidebar = min(224, window.width * 0.41)
        let content = CGRect(x: window.minX + sidebar + 18, y: window.minY + 12,
                             width: window.width - sidebar - 36, height: window.height - 64)
        let anchor = list ?? content
        let width = min(max(272, anchor.width + PermissionSettingsGuide.rowInset + PermissionSettingsGuide.outerInset),
                        available.width)
        let x = min(max(anchor.minX - PermissionSettingsGuide.rowInset, available.minX), available.maxX - width)
        let listBottom = list?.minY ?? window.minY + max(window.height * 0.22, height + 18)
        let gap: CGFloat = 16
        let idealY = listBottom - height - gap
        if let list, idealY < available.minY {
            let sideWidth: CGFloat = 292
            let sideY = min(max(list.midY - height / 2, available.minY), available.maxY - height)
            if list.minX - gap - sideWidth >= available.minX {
                return (CGRect(x: list.minX - gap - sideWidth, y: sideY, width: sideWidth, height: height),
                        list, .right)
            }
            if list.maxX + gap + sideWidth <= available.maxX {
                return (CGRect(x: list.maxX + gap, y: sideY, width: sideWidth, height: height),
                        list, .left)
            }
        }
        let y = min(max(idealY, available.minY), available.maxY - height)
        let frame = CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(.down), height: height)
        let fallbackDropArea = CGRect(x: content.minX, y: frame.maxY,
                                      width: content.width, height: max(0, content.maxY - frame.maxY))
        return (frame, list ?? fallbackDropArea, .up)
    }
}

private struct PermissionSettingsWindow: Sendable {
    static let bundleID = "com.apple.systempreferences"
    let id: CGWindowID
    let owner: pid_t
    let bounds: CGRect

    static func current() -> Self? {
        guard let settings = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for entry in windows {
            guard entry[kCGWindowOwnerPID as String] as? pid_t == settings.processIdentifier,
                  entry[kCGWindowLayer as String] as? Int == 0,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let dictionary = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary),
                  bounds.width >= 400, bounds.height >= 260 else { continue }
            return Self(id: id, owner: settings.processIdentifier, bounds: bounds)
        }
        return nil
    }

    func onScreen(_ rect: CGRect, relativeTo top: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }

    func listBounds() -> CGRect? {
        let application = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(application, 0.12)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        let frameAttributes = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        for window in windows {
            AXUIElementSetMessagingTimeout(window, 0.12)
            var rawFields: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(window, frameAttributes, [], &rawFields) == .success,
                  let fields = rawFields as? [Any], fields.count == 2,
                  let frame = Self.frame(position: fields[0], size: fields[1]),
                  abs(frame.minX - bounds.minX) < 3, abs(frame.minY - bounds.minY) < 3,
                  abs(frame.width - bounds.width) < 3, abs(frame.height - bounds.height) < 3 else { continue }
            var remaining = 48
            return findList(in: window, viewport: bounds, group: nil, remaining: &remaining)
        }
        return nil
    }

    private func findList(in element: AXUIElement, viewport: CGRect, group: CGRect?, remaining: inout Int) -> CGRect? {
        guard remaining > 0, !Task.isCancelled else { return nil }
        remaining -= 1
        AXUIElementSetMessagingTimeout(element, 0.12)
        let attributes = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute] as CFArray
        var rawFields: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, attributes, [], &rawFields)
        if status == .cannotComplete { remaining = 0 }
        guard status == .success, let fields = rawFields as? [Any], fields.count == 4,
              let role = fields[0] as? String else { return nil }
        let frame = Self.frame(position: fields[1], size: fields[2])
        if let frame, frame.maxX <= bounds.minX + bounds.width * 0.43 { return nil }
        if role == kAXListRole || role == kAXTableRole || role == kAXOutlineRole {
            guard let visible = frame?.intersection(viewport), !visible.isNull, visible.width >= 200,
                  visible.minX >= bounds.minX + bounds.width * 0.20 else { return nil }
            if let group, abs(group.minX - visible.minX) < 12, abs(group.minY - visible.minY) < 14,
               abs(group.width - visible.width) < 20, group.maxY >= visible.maxY, group.maxY - visible.maxY <= 40 {
                return group.intersection(bounds)
            }
            return visible
        }
        let clip = role == kAXScrollAreaRole ? frame.map { viewport.intersection($0) } ?? viewport : viewport
        guard !clip.isNull else { return nil }
        let parent = role == kAXGroupRole ? frame ?? group : group
        for child in fields[3] as? [AXUIElement] ?? [] {
            if let list = findList(in: child, viewport: clip, group: parent, remaining: &remaining) { return list }
        }
        return nil
    }

    private static func frame(position: Any, size: Any) -> CGRect? {
        guard CFGetTypeID(position as CFTypeRef) == AXValueGetTypeID(),
              CFGetTypeID(size as CFTypeRef) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }
}
