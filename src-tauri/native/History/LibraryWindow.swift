import AppKit
import AVFoundation
import AVKit
import UniformTypeIdentifiers

@MainActor
final class LibraryWindow: NSWindowController {
    private static let contentTopInset: CGFloat = 10
    private static let thumbnailSpacing: CGFloat = 8

    private let library: RecordingLibrary
    private let onOpen: (URL) -> Void
    private let list = HistoryTable(rowHeight: 90, spacing: LibraryWindow.thumbnailSpacing, topInset: 0, selectsFirstRow: true,
                                    rowAspectRatio: RecordingHistoryRow.aspectRatio, scrollerSize: .small)
    private let split = NSSplitViewController()
    private let playerPreview = RecordingHistoryPreview(frame: .zero)
    private lazy var previewPane = makePreviewPane()
    private let selectionTitle = NSTextField(labelWithString: "")
    private let selectionDetail = NSTextField(labelWithString: "")
    private let editButton = Kap2ActionButton()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var items: [UUID: RecordingLibrary.HistoryItem] = [:]
    private var refreshTask: Task<Void, Never>?
    private var openTask: Task<Void, Never>?
    private var actionIssue: String?
    private var sidebarObservation: NSKeyValueObservation?
    private let thumbnails = NSCache<NSUUID, Preview>()
    private var pending: [UUID: PreviewRequest] = [:]
    private var selectedSource: PreviewSource?

    private struct PreviewSource: Equatable {
        let url: URL
        let fingerprint: RecordingEntry.Fingerprint
    }

    private struct PreviewRequest {
        let id: UUID
        let source: PreviewSource
        let task: Task<Void, Never>
    }

    private struct PreviewMedia: Sendable {
        let duration: Double
        let frameRate: Int
        let size: CGSize?
        let frame: CGImage?
    }

    private final class Preview {
        let source: PreviewSource
        let media: PreviewMedia?
        let image: NSImage?
        init(source: PreviewSource, media: PreviewMedia?) {
            self.source = source
            self.media = media
            image = media?.frame.map { NSImage(cgImage: $0, size: .zero) }
        }
    }

    init(library: RecordingLibrary = .shared, onOpen: @escaping (URL) -> Void) {
        self.library = library
        self.onOpen = onOpen
        let toggleTitle = L10n.text("history.recording.toggleList")
        let toggle = RecordingHistorySidebarButton()
        toggle.action = #selector(toggleList)
        let importTitle = L10n.text("menu.openVideo")
        let importButton = Kap2ActionButton(title: importTitle, target: nil, action: #selector(chooseFiles))
        let window = makeHistoryWindow(L10n.text("history.recording.title"), contentSize: NSSize(width: 960, height: 640),
            sidebarItem: Self.toolbarItem("RecordingHistoryList", title: toggleTitle, button: toggle),
            trailingItem: Self.toolbarItem("RecordingHistoryOpenVideo", title: importTitle, button: importButton))
        super.init(window: window)
        toggle.target = self
        importButton.target = self

        thumbnails.countLimit = 64
        list.bindRow = { [weak self] id, reused in self?.bindRow(id, reused: reused) }
        list.onVisibleRows = { [weak self] ids in self?.loadPreviews(ids) }
        list.onSelectionChange = { [weak self] in self?.updateSelection() }
        list.onShortcut = { [weak self] id, event in
            guard let self, DesktopShortcut.accept.matches(event) else { return false }
            openRecording(id)
            return true
        }
        list.isHidden = true
        window.historyTable = list
        window.onShortcut = { [weak self] event in self?.playerPreview.handleShortcut(event) == true }

        installLayout(in: window)
        sidebarObservation = split.splitViewItems.first?.observe(\.isCollapsed, options: [.initial, .new]) { [weak toggle] _, change in
            guard let collapsed = change.newValue else { return }
            MainActor.assumeIsolated { toggle?.updateCollapsed(collapsed) }
        }
        updateStatus()
        updateSelection()
        NotificationCenter.default.addObserver(self, selector: #selector(libraryChanged),
            name: RecordingLibrary.changed, object: library)
        NotificationCenter.default.addObserver(self, selector: #selector(updateStatus),
            name: RecordingLibrary.issue, object: library)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(pausePreview),
            name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosing),
            name: NSWindow.willCloseNotification, object: window)
    }

    required init?(coder: NSCoder) { nil }

    private static func toolbarItem(_ identifier: String, title: String, button: NSButton) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier(identifier))
        item.label = title
        item.toolTip = title
        item.view = button
        return item
    }

    private func installLayout(in window: NSWindow) {
        let frame = window.frame
        let root = FileDropView(frame: window.contentView?.bounds ?? .zero)
        root.onDrop = { [weak self] urls in self?.importFiles(urls) }
        let sidebar = NSViewController()
        sidebar.view = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 0))
        sidebar.view.addSubview(list)
        list.translatesAutoresizingMaskIntoConstraints = false
        let listPane: NSSplitViewItem
        let listTop: NSLayoutConstraint
        // NSTableView places half the row spacing above the first thumbnail.
        let topSpacing = Self.contentTopInset - Self.thumbnailSpacing / 2
        let preview = NSViewController()
        if #available(macOS 26.0, *) {
            configureSidebarWindow(window)
            listPane = NSSplitViewItem(sidebarWithViewController: sidebar)
            // Let the native scroll view extend under the toolbar for AppKit's edge effect.
            sidebar.view.additionalSafeAreaInsets.top = topSpacing
            listTop = list.topAnchor.constraint(equalTo: sidebar.view.topAnchor)
            let header = RecordingHistoryHeaderBackground()
            header.translatesAutoresizingMaskIntoConstraints = false
            sidebar.view.addSubview(header, positioned: .above, relativeTo: list)
            NSLayoutConstraint.activate([
                header.leadingAnchor.constraint(equalTo: sidebar.view.leadingAnchor),
                header.trailingAnchor.constraint(equalTo: sidebar.view.trailingAnchor),
                header.topAnchor.constraint(equalTo: sidebar.view.topAnchor),
                header.bottomAnchor.constraint(equalTo: sidebar.view.safeAreaLayoutGuide.topAnchor)
            ])
            let detail = NSView()
            preview.view = detail
            detail.addSubview(previewPane)
            previewPane.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                previewPane.leadingAnchor.constraint(equalTo: detail.safeAreaLayoutGuide.leadingAnchor),
                previewPane.trailingAnchor.constraint(equalTo: detail.trailingAnchor),
                previewPane.topAnchor.constraint(equalTo: detail.safeAreaLayoutGuide.topAnchor),
                previewPane.bottomAnchor.constraint(equalTo: detail.bottomAnchor)
            ])
        } else {
            listPane = NSSplitViewItem(viewController: sidebar)
            listTop = list.topAnchor.constraint(equalTo: sidebar.view.safeAreaLayoutGuide.topAnchor, constant: topSpacing)
            preview.view = previewPane
        }
        listPane.minimumThickness = 168
        listPane.maximumThickness = 350
        listPane.holdingPriority = .defaultLow + 1
        listPane.canCollapse = true
        listPane.canCollapseFromWindowResize = false
        listPane.collapseBehavior = .preferResizingSiblingsWithFixedSplitView

        let previewItem = NSSplitViewItem(viewController: preview)
        previewItem.minimumThickness = 360
        if #available(macOS 26.0, *) { previewItem.automaticallyAdjustsSafeAreaInsets = true }

        let controller = NSViewController()
        controller.view = root
        controller.addChild(split)
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        split.addSplitViewItem(listPane)
        split.addSplitViewItem(previewItem)
        root.addSubview(split.view)
        split.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            list.leadingAnchor.constraint(equalTo: sidebar.view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: sidebar.view.trailingAnchor),
            listTop,
            list.bottomAnchor.constraint(equalTo: sidebar.view.bottomAnchor),
            split.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            split.view.topAnchor.constraint(equalTo: root.topAnchor),
            split.view.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        window.contentViewController = controller
        if window.frame != frame { window.setFrame(frame, display: false) }
    }

    private func makePreviewPane() -> NSView {
        selectionTitle.font = .systemFont(ofSize: 13, weight: .medium)
        selectionTitle.lineBreakMode = .byTruncatingMiddle
        selectionTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        selectionDetail.font = .systemFont(ofSize: 11)
        selectionDetail.textColor = .secondaryLabelColor
        let labels = NSStackView(views: [selectionTitle, selectionDetail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        editButton.title = L10n.text("common.edit")
        editButton.toolTip = DesktopShortcut.accept.tooltip(editButton.title)
        editButton.target = self
        editButton.action = #selector(openSelection)
        editButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let selectionRow = NSStackView(views: [labels, NSView(), editButton])
        selectionRow.alignment = .centerY
        selectionRow.spacing = 12

        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 2
        let footer = NSStackView(views: [selectionRow, status])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 6
        let pane = NSView()
        for view in [playerPreview as NSView, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            pane.addSubview(view)
        }
        let inset: CGFloat = 16
        NSLayoutConstraint.activate([
            selectionRow.widthAnchor.constraint(equalTo: footer.widthAnchor),
            status.widthAnchor.constraint(equalTo: footer.widthAnchor),
            playerPreview.topAnchor.constraint(equalTo: pane.topAnchor, constant: Self.contentTopInset),
            playerPreview.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: inset),
            playerPreview.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -inset),
            playerPreview.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),
            footer.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: inset),
            footer.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -inset),
            footer.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -inset)
        ])
        return pane
    }

    @objc private func toggleList() {
        guard let window, let listPane = split.splitViewItems.first else { return }
        let frame = window.frame
        listPane.isCollapsed.toggle()
        // AppKit can grow a narrow window to restore the previous list width.
        if window.frame != frame { window.setFrame(frame, display: false) }
        if listPane.isCollapsed { loadPreviews([]) }
    }

    func present() {
        if window?.isVisible == false {
            actionIssue = nil
            updateStatus()
            list.isHidden = true
            playerPreview.showMessage(L10n.text("common.loading"))
        }
        if let window { presentDockWindow(window) }
        refresh()
    }

    func importFiles(_ urls: [URL]) {
        var opened: [URL] = []
        var ids = Set<UUID>()
        var failures: [String] = []
        for url in urls {
            do {
                let entry = try library.register(url)
                if ids.insert(entry.id).inserted { opened.append(try library.sourceURL(entry.id)) }
            } catch {
                failures.append("\(url.lastPathComponent) · \(L10n.describe(error))")
            }
        }
        if opened.isEmpty { present() }
        else { opened.forEach(onOpen) }
        actionIssue = failures.isEmpty ? nil : failures.joined(separator: "\n")
        updateStatus()
    }

    @objc func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = VideoInput.contentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        let accept: (NSApplication.ModalResponse) -> Void = { [weak self] result in
            if result == .OK { self?.importFiles(panel.urls) }
        }
        if let window, window.isKeyWindow { panel.beginSheetModal(for: window, completionHandler: accept) }
        else {
            NSApp.activate(ignoringOtherApps: true)
            panel.begin(completionHandler: accept)
        }
    }

    @objc private func openSelection() {
        if let id = list.selectedID { openRecording(id) }
    }

    private func openRecording(_ id: UUID) {
        guard openTask == nil else { return }
        openTask = Task { [weak self, library] in
            do {
                let url = try await library.checkedHistorySource(id)
                guard !Task.isCancelled, let self else { return }
                openTask = nil
                onOpen(url)
            } catch {
                guard !Task.isCancelled, let self else { return }
                openTask = nil
                actionIssue = L10n.describe(error)
                updateStatus()
                refresh()
            }
        }
    }

    @objc private func libraryChanged() { refresh() }

    @objc private func updateStatus() {
        status.stringValue = actionIssue ?? library.lastError ?? ""
        status.isHidden = status.stringValue.isEmpty
    }

    @objc private func windowClosing() {
        refreshTask?.cancel()
        refreshTask = nil
        openTask?.cancel()
        openTask = nil
        playerPreview.clear()
        selectedSource = nil
        list.isHidden = true
        loadPreviews([])
        do { try library.flush() } catch { library.report(error) }
    }

    @objc private func pausePreview() { playerPreview.pause() }

    @objc private func refresh() {
        guard window?.isVisible == true, refreshTask == nil else { return }
        refreshTask = Task { [weak self, library] in
            guard let rows = await library.refreshHistory(), !Task.isCancelled, let self else { return }
            refreshTask = nil
            var seen = Set<UUID>()
            let uniqueRows = rows.filter { seen.insert($0.entry.id).inserted }
            items = Dictionary(uniqueKeysWithValues: uniqueRows.map { ($0.entry.id, $0) })
            list.isHidden = uniqueRows.isEmpty
            list.update(uniqueRows.map { $0.entry.id }, emptyMessage: "")
            updateSelection()
            updateStatus()
        }
    }

    private func cachedPreview(for item: RecordingLibrary.HistoryItem) -> Preview? {
        thumbnails.object(forKey: item.entry.id as NSUUID).flatMap { cached in
            cached.source == PreviewSource(url: item.url, fingerprint: item.entry.fingerprint) ? cached : nil
        }
    }

    private func bindRow(_ id: UUID, reused: HistoryRow?) -> HistoryRow? {
        guard let item = items[id] else { return nil }
        let row = reused as? RecordingHistoryRow ?? RecordingHistoryRow(id)
        let cached = cachedPreview(for: item)
        row.configure(id: id, name: item.url.lastPathComponent, image: cached?.image)
        return row
    }

    private func updateSelection() {
        guard let id = list.selectedID, let item = items[id] else {
            selectedSource = nil
            selectionTitle.stringValue = ""
            selectionDetail.stringValue = ""
            editButton.isEnabled = false
            playerPreview.showMessage(L10n.text("history.recording.empty"))
            return
        }
        let entry = item.entry
        let source = PreviewSource(url: item.url, fingerprint: entry.fingerprint)
        if selectedSource != source {
            playerPreview.clear()
            selectedSource = source
        }
        let preview = cachedPreview(for: item)
        let name = item.url.lastPathComponent
        selectionTitle.stringValue = name
        selectionTitle.toolTip = name
        editButton.isEnabled = true
        editButton.setAccessibilityLabel(L10n.text("history.recording.editNamed", ["filename": name]))
        let date = historyTimestamp(entry.recordedAt)
        if let duration = preview?.media?.duration ?? entry.duration, duration.isFinite,
           let rate = preview?.media?.frameRate ?? entry.frameRate {
            selectionDetail.stringValue = "\(VideoTimecode.format(duration, frameRate: rate))  ·  \(date)"
        } else {
            selectionDetail.stringValue = date
        }
        if let size = preview?.media?.size, size.width > 0, size.height > 0 {
            playerPreview.show(source: item.url, size: size)
        } else {
            let message = preview == nil ? "common.loading" : "history.recording.unavailable"
            playerPreview.showMessage(L10n.text(message))
        }
    }

    private func loadPreviews(_ visible: [UUID]) {
        var ids = visible
        if let selected = list.selectedID, !ids.contains(selected) { ids.insert(selected, at: 0) }
        if window?.isVisible != true || list.isHidden { ids = [] }
        let sources = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            items[id].map { (id, PreviewSource(url: $0.url, fingerprint: $0.entry.fingerprint)) }
        })
        for (id, request) in pending where sources[id] != request.source {
            request.task.cancel()
            pending[id] = nil
        }
        for id in ids {
            guard let source = sources[id], pending[id] == nil,
                  thumbnails.object(forKey: id as NSUUID)?.source != source else { continue }
            let token = UUID()
            let task = Task(priority: .utility) { [weak self] in
                let media = await Self.loadPreview(source.url)
                guard !Task.isCancelled, let self, pending[id]?.id == token else { return }
                pending[id] = nil
                thumbnails.setObject(Preview(source: source, media: media), forKey: id as NSUUID)
                if let media, let size = media.size {
                    library.updateMetadata(id, duration: media.duration, size: size, frameRate: media.frameRate,
                                           matching: source.fingerprint)
                }
                list.refresh(id)
                if list.selectedID == id { updateSelection() }
            }
            pending[id] = PreviewRequest(id: token, source: source, task: task)
        }
    }

    private nonisolated static func loadPreview(_ url: URL) async -> PreviewMedia? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0,
              let track = try? await asset.loadTracks(withMediaType: .video).first, !Task.isCancelled else { return nil }
        let size = try? await VideoGeometry.load(track).size
        let rate = VideoTimecode.nominalRate(Double((try? await track.load(.nominalFrameRate)) ?? 0))
        guard !Task.isCancelled else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 288, height: 162)
        let time = CMTime(seconds: min(1.2, duration * 0.12), preferredTimescale: 600)
        let tolerance = CMTime(value: 1, timescale: 5)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var frame = try? await generator.image(at: time).image
        if frame == nil && !Task.isCancelled {
            generator.requestedTimeToleranceBefore = .positiveInfinity
            generator.requestedTimeToleranceAfter = .positiveInfinity
            frame = try? await generator.image(at: time).image
        }
        guard !Task.isCancelled else { return nil }
        return PreviewMedia(duration: duration, frameRate: rate, size: size, frame: frame)
    }
}

@MainActor
private final class RecordingHistoryHeaderBackground: NSVisualEffectView {
    init() {
        super.init(frame: .zero)
        material = .titlebar
        blendingMode = .withinWindow
        state = .followsWindowActiveState
        setAccessibilityElement(false)
        // Fade the titlebar material into the native scroll edge.
        maskImage = NSImage(size: NSSize(width: 1, height: 64), flipped: false) { rect in
            let colors = [NSColor.clear, NSColor(white: 1, alpha: 0.62), NSColor(white: 1, alpha: 0.88)]
            NSGradient(colors: colors, atLocations: [0, 0.43, 1], colorSpace: .deviceRGB)?.draw(in: rect, angle: 90)
            return true
        }
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class RecordingHistorySidebarButton: Kap2ActionButton {
    private static let expandedImage = makeIcon(collapsed: false)
    private static let collapsedImage = makeIcon(collapsed: true)
    private var tracking: NSTrackingArea?
    private var hovered = false {
        didSet {
            guard hovered != oldValue else { return }
            contentTintColor = hovered ? .labelColor : .secondaryLabelColor
            needsDisplay = true
        }
    }

    init() {
        super.init(frame: .zero)
        isBordered = false
        imageScaling = .scaleNone
        contentTintColor = .secondaryLabelColor
        widthAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        updateCollapsed(false)
    }

    required init?(coder: NSCoder) { nil }

    func updateCollapsed(_ collapsed: Bool) {
        image = collapsed ? Self.collapsedImage : Self.expandedImage
        let title = collapsed ? L10n.text("history.recording.showList") : L10n.text("history.recording.hideList")
        setAccessibilityLabel(title)
        toolTip = title
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = nil
        let rect = cursorHitRect
        guard !rect.isEmpty else {
            hovered = false
            return
        }
        let area = NSTrackingArea(rect: rect, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseMoved(with event: NSEvent) {
        hovered = cursorHitRect.contains(convert(event.locationInWindow, from: nil))
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovered || isHighlighted {
            let diameter = min(bounds.width, bounds.height)
            let background = NSRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2,
                                    width: diameter, height: diameter)
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.11 : 0.06).setFill()
            NSBezierPath(ovalIn: background).fill()
        }
        super.draw(dirtyRect)
    }

    private static func makeIcon(collapsed: Bool) -> NSImage {
        let icon = NSImage(size: NSSize(width: 13, height: 11), flipped: false) { rect in
            let border = rect.insetBy(dx: 0.5, dy: 0.5)
            let outline = NSBezierPath(roundedRect: border, xRadius: 2, yRadius: 2)
            let inset: CGFloat = collapsed ? 2.5 : 0
            let divider = rect.minX + (collapsed ? 3.5 : 4.5)
            outline.move(to: NSPoint(x: divider, y: border.minY + inset))
            outline.line(to: NSPoint(x: divider, y: border.maxY - inset))
            outline.lineCapStyle = .round
            outline.lineWidth = 1
            NSColor.black.setStroke()
            outline.stroke()
            return true
        }
        icon.isTemplate = true
        return icon
    }
}

@MainActor
private final class RecordingHistoryPreview: NSView {
    private let video = AVPlayerView()
    private let media = PreviewMediaFrame(cornerRadius: 12)
    private let message = NSTextField(wrappingLabelWithString: "")
    private var source: URL?
    private var videoSize = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        video.videoGravity = .resizeAspect
        video.controlsStyle = .inline
        media.isHidden = true
        media.addSubview(video)
        addSubview(media)
        message.alignment = .center
        message.textColor = .secondaryLabelColor
        message.translatesAutoresizingMaskIntoConstraints = false
        addSubview(message)
        NSLayoutConstraint.activate([
            message.centerXAnchor.constraint(equalTo: centerXAnchor),
            message.centerYAnchor.constraint(equalTo: centerYAnchor),
            message.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            message.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        guard videoSize.width > 0, videoSize.height > 0 else { return }
        let scale = min(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        media.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                             width: size.width, height: size.height)
        video.frame = media.bounds
    }

    func show(source: URL, size: CGSize) {
        if self.source != source {
            pause()
            self.source = source
            video.player = AVPlayer(url: source)
        }
        videoSize = size
        message.isHidden = true
        media.isHidden = false
        needsLayout = true
    }

    func showMessage(_ text: String) {
        clear()
        message.stringValue = text
        message.isHidden = false
    }

    func pause() { video.player?.pause() }

    func handleShortcut(_ event: NSEvent) -> Bool {
        guard DesktopShortcut.space.matches(event), let player = video.player else { return false }
        if let control = window?.firstResponder as? NSControl, !(control is NSTableView) { return false }
        if !event.isARepeat { player.togglePreviewPlayback() }
        return true
    }

    func clear() {
        pause()
        video.player = nil
        media.isHidden = true
        source = nil
        videoSize = .zero
    }
}
