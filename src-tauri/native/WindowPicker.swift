import AppKit
import ScreenCaptureKit

@MainActor
final class WindowPicker: NSWindowController, NSWindowDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private static let columns = 3
    private static let cardID = NSUserInterfaceItemIdentifier("WindowCard")
    private let grid = WindowGrid()
    private let scroll = NSScrollView()
    private let message = NSTextField(labelWithString: "Loading Windows…")
    private let chosenID: CGWindowID?
    private let complete: (SCWindow?) -> Void
    private var candidates: [SCWindow] = []
    private var chosen: SCWindow?
    private var sourcesTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var pendingPreviews = Set<IndexPath>()
    private var attemptedPreviews = Set<IndexPath>()
    private var previews: [IndexPath: NSImage] = [:]

    init(screen: NSScreen, level: NSWindow.Level, chosenID: CGWindowID?, complete: @escaping (SCWindow?) -> Void) {
        self.chosenID = chosenID
        self.complete = complete
        let available = screen.visibleFrame.insetBy(dx: 20, dy: 16)
        let size = CGSize(width: min(720, available.width), height: min(650, available.height))
        let rect = CGRect(x: available.midX - size.width / 2, y: available.midY - size.height / 2,
                          width: size.width, height: size.height)
        let panel = NSPanel(contentRect: rect, styleMask: [.titled, .closable], backing: .buffered, defer: false, screen: screen)
        super.init(window: panel)
        setCenteredWindowTitle("Choose a Window to Record", on: panel)
        panel.level = level
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.backgroundColor = .windowBackgroundColor
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.setFrameOrigin(CGPoint(x: available.midX - panel.frame.width / 2,
                                     y: available.midY - panel.frame.height / 2))

        let layout = NSCollectionViewFlowLayout()
        let inset: CGFloat = 14
        let cardWidth = floor((size.width - inset * CGFloat(Self.columns + 1)) / CGFloat(Self.columns))
        layout.sectionInset = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        layout.minimumInteritemSpacing = inset
        layout.minimumLineSpacing = inset
        layout.itemSize = CGSize(width: cardWidth, height: floor((cardWidth - 16) * 9 / 16) + 62)
        grid.collectionViewLayout = layout
        grid.backgroundColors = [.clear]
        grid.isSelectable = true
        grid.allowsMultipleSelection = false
        grid.dataSource = self
        grid.delegate = self
        grid.register(WindowCardItem.self, forItemWithIdentifier: Self.cardID)
        grid.onChoose = { [weak self] index in self?.choose(index) }

        grid.frame = CGRect(origin: .zero, size: size)
        grid.autoresizingMask = [.width]
        scroll.documentView = grid
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autoresizingMask = [.width, .height]
        scroll.frame = CGRect(origin: .zero, size: size)
        message.textColor = .secondaryLabelColor
        message.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView(frame: scroll.frame)
        content.addSubview(scroll)
        content.addSubview(message)
        panel.contentView = content
        NSLayoutConstraint.activate([
            message.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
        panel.initialFirstResponder = grid
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        window?.makeKeyAndOrderFront(nil)
        sourcesTask = Task { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard let self, !Task.isCancelled else { return }
                candidates = content.windows.filter(Self.isRecordable)
                message.stringValue = "No Windows Available"
                message.isHidden = !candidates.isEmpty
                grid.reloadData()
                if let chosenID, let index = candidates.firstIndex(where: { $0.windowID == chosenID }) {
                    grid.selectItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .nearestVerticalEdge)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.message.stringValue = "Could Not Load Windows"
            }
        }
    }

    private static func isRecordable(_ window: SCWindow) -> Bool {
        guard window.windowLayer == 0, window.frame.width >= 80, window.frame.height >= 60,
              let application = window.owningApplication, application.processID != ProcessInfo.processInfo.processIdentifier,
              let running = NSRunningApplication(processIdentifier: application.processID) else { return false }
        return running.activationPolicy != .prohibited
            && (running.activationPolicy == .regular || !(window.title ?? "").isEmpty)
    }

    func windowWillClose(_ notification: Notification) {
        sourcesTask?.cancel()
        previewTask?.cancel()
        pendingPreviews.removeAll()
        complete(chosen)
    }

    private func choose(_ index: Int) {
        guard candidates.indices.contains(index) else { return }
        chosen = candidates[index]
        close()
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        candidates.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: Self.cardID, for: path) as! WindowCardItem
        item.card.configure(window: candidates[path.item], image: previews[path], attempted: attemptedPreviews.contains(path))
        item.card.onChoose = { [weak self] in self?.choose(path.item) }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem, forRepresentedObjectAt path: IndexPath) {
        guard !attemptedPreviews.contains(path) else { return }
        pendingPreviews.insert(path)
        loadPreviews()
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt path: IndexPath) {
        pendingPreviews.remove(path)
    }

    private func loadPreviews() {
        guard previewTask == nil else { return }
        previewTask = Task { [weak self] in
            while let self, !Task.isCancelled, let path = pendingPreviews.min() {
                pendingPreviews.remove(path)
                attemptedPreviews.insert(path)
                let image = await Self.thumbnail(of: candidates[path.item])
                guard !Task.isCancelled else { return }
                previews[path] = image
                (grid.item(at: path) as? WindowCardItem)?.card.showPreview(image, attempted: true)
            }
            self?.previewTask = nil
        }
    }

    private static func thumbnail(of window: SCWindow) async -> NSImage? {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let size = filter.contentRect.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let scale = min(CGFloat(filter.pointPixelScale), 460 / size.width, 260 / size.height)
        let config = SCStreamConfiguration()
        config.width = max(2, Int(size.width * scale) / 2 * 2)
        config.height = max(2, Int(size.height * scale) / 2 * 2)
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}

private final class WindowGrid: NSCollectionView {
    var onChoose: ((Int) -> Void)?

    override func accessibilityChildren() -> [Any]? {
        visibleItems()
            .compactMap { item in indexPath(for: item).map { ($0, item.view) } }
            .sorted { $0.0 < $1.0 }
            .map { $0.1 }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 || event.keyCode == 76 {
            onChoose?(selectionIndexPaths.first?.item ?? 0)
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class WindowCardItem: NSCollectionViewItem {
    var card: WindowCard { view as! WindowCard }
    override func loadView() { view = WindowCard() }
    override var isSelected: Bool { didSet { card.selected = isSelected } }
}

private final class WindowCard: NSButton {
    var onChoose: (() -> Void)?
    var selected = false { didSet { needsDisplay = true } }
    private var hovered = false
    private var tracking: NSTrackingArea?
    private let preview = NSImageView()
    private let placeholder = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let appName = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        focusRingType = .default
        target = self
        action = #selector(activate)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityChildren([])

        preview.imageScaling = .scaleProportionallyUpOrDown
        placeholder.font = .systemFont(ofSize: 11)
        placeholder.textColor = .secondaryLabelColor
        placeholder.alignment = .center
        placeholder.lineBreakMode = .byTruncatingTail
        for child in [preview as NSView, placeholder] {
            child.translatesAutoresizingMaskIntoConstraints = false
        }
        let media = Kap2SurfaceStack()
        media.style(cornerRadius: 12)
        media.layer?.masksToBounds = true
        media.addSubview(preview)
        media.addSubview(placeholder)
        icon.imageScaling = .scaleProportionallyUpOrDown
        appName.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.font = .systemFont(ofSize: 11)
        titleLabel.textColor = .secondaryLabelColor
        for label in [appName, titleLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let identity = NSStackView(views: [icon, appName])
        identity.spacing = 6
        identity.alignment = .centerY
        let column = NSStackView(views: [media, identity, titleLabel])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
        column.setCustomSpacing(8, after: media)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            media.widthAnchor.constraint(equalTo: column.widthAnchor),
            identity.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            preview.topAnchor.constraint(equalTo: media.topAnchor),
            preview.bottomAnchor.constraint(equalTo: media.bottomAnchor),
            preview.leadingAnchor.constraint(equalTo: media.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: media.trailingAnchor),
            placeholder.widthAnchor.constraint(lessThanOrEqualTo: media.widthAnchor, constant: -10),
            placeholder.centerXAnchor.constraint(equalTo: media.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: media.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(window: SCWindow, image: NSImage?, attempted: Bool) {
        let app = window.owningApplication
        let name = app?.applicationName ?? "Window"
        let title = window.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled Window"
        appName.stringValue = name
        titleLabel.stringValue = title
        icon.image = app.flatMap { NSRunningApplication(processIdentifier: $0.processID)?.icon }
            ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        setAccessibilityLabel("\(name), \(title)")
        toolTip = title
        hovered = false
        showPreview(image, attempted: attempted)
    }

    func showPreview(_ image: NSImage?, attempted: Bool) {
        preview.image = image
        placeholder.isHidden = image != nil
        placeholder.stringValue = attempted ? "Preview Unavailable" : "Loading Preview…"
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        if hovered || selected || isHighlighted {
            let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 16, yRadius: 16)
            NSColor.controlAccentColor.withAlphaComponent(selected || isHighlighted ? 0.18 : 0.10).setFill()
            shape.fill()
            if selected {
                NSColor.controlAccentColor.setStroke()
                shape.lineWidth = 1.5
                shape.stroke()
            }
        }
        super.draw(dirtyRect)
    }

    @objc private func activate() { onChoose?() }
}
