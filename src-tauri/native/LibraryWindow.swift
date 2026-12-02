import AppKit
import AVFoundation
import UniformTypeIdentifiers

@MainActor
class FileDropView: NSView {
    var onDrop: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        wantsLayer = true
        layer?.cornerRadius = 20
    }

    required init?(coder: NSCoder) { nil }

    private func urls(_ sender: any NSDraggingInfo) -> [URL] {
        let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [NSURL] ?? []
        return files.map { $0 as URL }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let valid = urls(sender).contains(where: VideoInput.supports)
        layer?.borderWidth = valid ? 2 : 0
        layer?.borderColor = NSColor.systemPurple.cgColor
        return valid ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { layer?.borderWidth = 0 }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        layer?.borderWidth = 0
        let files = urls(sender)
        guard !files.isEmpty else { return false }
        onDrop?(files)
        return true
    }
}

@MainActor
private final class HistoryList: NSStackView {
    override var isFlipped: Bool { true }
}

@MainActor
final class LibraryWindow: NSWindowController {
    private let library: RecordingLibrary
    private let onOpen: (URL) -> Void
    private let list = HistoryList(frame: CGRect(x: 0, y: 0, width: 640, height: 1))
    private let scroll = NSScrollView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var loadTask: Task<Void, Never>?
    private var thumbnails: [UUID: (RecordingEntry.Fingerprint, NSImage)] = [:]

    init(library: RecordingLibrary = .shared, onOpen: @escaping (URL) -> Void) {
        self.library = library
        self.onOpen = onOpen
        let window = makeHistoryWindow(L10n.text("history.recording.title"))
        super.init(window: window)

        let hint = NSTextField(labelWithString: L10n.text("history.recording.drop"))
        hint.textColor = .secondaryLabelColor
        let importButton = NSButton(title: L10n.text("menu.openVideo"), target: self, action: #selector(chooseFiles))
        let header = NSStackView(views: [hint, NSView(), importButton])
        header.spacing = 12
        let windowInset: CGFloat = 16
        let scrollInset: CGFloat = 4
        let listInset = windowInset - scrollInset
        let horizontalInsets = 2 * listInset
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 10
        list.edgeInsets = NSEdgeInsets(top: 8, left: listInset, bottom: 0, right: listInset)
        list.autoresizingMask = [.width]
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 2
        showIssue(nil)
        let content = NSStackView(views: [header, scroll, status])
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        let root = FileDropView()
        root.onDrop = { [weak self] urls in self?.importFiles(urls) }
        root.addSubview(content)
        window.contentView = root
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: scrollInset),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -scrollInset),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: windowInset),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -windowInset),
            header.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -horizontalInsets),
            scroll.widthAnchor.constraint(equalTo: content.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
            status.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -horizontalInsets)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(libraryChanged),
            name: RecordingLibrary.changed, object: library)
        NotificationCenter.default.addObserver(self, selector: #selector(libraryIssue),
            name: RecordingLibrary.issue, object: library)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshFiles),
            name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosing),
            name: NSWindow.willCloseNotification, object: window)
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        library.scanRecordings()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        reload()
    }

    func importFiles(_ urls: [URL]) {
        var first: URL?
        var failures: [String] = []
        for url in urls {
            do {
                let entry = try library.register(url)
                if first == nil { first = try library.sourceURL(entry.id) }
            } catch {
                failures.append("\(url.lastPathComponent) · \(L10n.describe(error))")
            }
        }
        reload()
        if let first { onOpen(first) }
        else { present() }
        showIssue(failures.joined(separator: "\n"))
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

    @objc private func openEntry(_ sender: NSButton) {
        guard let value = sender.identifier?.rawValue, let id = UUID(uuidString: value) else { return }
        do { onOpen(try library.sourceURL(id)) }
        catch {
            refreshFiles()
            showIssue(L10n.describe(error))
        }
    }

    @objc private func libraryChanged() {
        if window?.isVisible == true { reload() }
    }

    @objc private func libraryIssue() { showIssue(library.lastError) }

    @objc private func refreshFiles() { reload(preservingScrollPosition: true) }

    private func showIssue(_ message: String?) {
        status.stringValue = message ?? ""
        status.isHidden = status.stringValue.isEmpty
    }

    @objc private func windowClosing() {
        loadTask?.cancel()
        do { try library.flush() } catch { library.report(error) }
    }

    private func reload(preservingScrollPosition: Bool = false) {
        let origin = preservingScrollPosition ? scroll.contentView.bounds.origin : .zero
        loadTask?.cancel()
        for view in list.arrangedSubviews {
            list.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        showIssue(library.lastError)
        var rows: [(RecordingEntry, URL, NSImageView, NSTextField)] = []
        for entry in library.recordings {
            guard let url = library.historyURL(for: entry) else { continue }
            let image = NSImageView()
            image.imageScaling = .scaleProportionallyUpOrDown
            image.wantsLayer = true
            image.layer?.cornerRadius = 10
            image.layer?.masksToBounds = true
            image.layer?.backgroundColor = NSColor.black.cgColor
            if let cached = thumbnails[entry.id], cached.0 == entry.fingerprint { image.image = cached.1 }
            let name = NSTextField(labelWithString: url.lastPathComponent)
            name.lineBreakMode = .byTruncatingMiddle
            name.font = .systemFont(ofSize: 13, weight: .medium)
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let detail = NSTextField(labelWithString: details(entry))
            detail.textColor = .secondaryLabelColor
            detail.font = .systemFont(ofSize: 11)
            detail.lineBreakMode = .byTruncatingTail
            detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let labels = NSStackView(views: [name, detail])
            labels.orientation = .vertical
            labels.alignment = .leading
            labels.spacing = 8
            labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let open = NSButton(title: L10n.text("common.edit"), target: self, action: #selector(openEntry(_:)))
            open.identifier = NSUserInterfaceItemIdentifier(entry.id.uuidString)
            open.setAccessibilityLabel(L10n.text("history.recording.editNamed", ["filename": name.stringValue]))
            open.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = Kap2SurfaceStack(frame: .zero)
            row.orientation = .horizontal
            row.spacing = 14
            row.alignment = .centerY
            row.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
            row.setViews([image, labels], in: .leading)
            row.setViews([open], in: .trailing)
            row.style(cornerRadius: 18)
            list.addArrangedSubview(row)
            NSLayoutConstraint.activate([
                row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -(list.edgeInsets.left + list.edgeInsets.right)),
                row.heightAnchor.constraint(equalToConstant: 108),
                image.widthAnchor.constraint(equalToConstant: 140),
                image.heightAnchor.constraint(equalToConstant: 80)
            ])
            rows.append((entry, url, image, detail))
        }
        if rows.isEmpty {
            let empty = NSTextField(labelWithString: L10n.text("history.recording.empty"))
            empty.textColor = .secondaryLabelColor
            list.addArrangedSubview(empty)
        }
        list.setFrameSize(NSSize(width: scroll.contentSize.width, height: max(1, list.fittingSize.height)))
        let proposed = CGRect(origin: origin, size: scroll.contentView.bounds.size)
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        loadTask = Task { [weak self] in
            guard let self else { return }
            for (entry, url, image, detail) in rows {
                guard !Task.isCancelled else { return }
                do {
                    let asset = AVURLAsset(url: url)
                    let duration = try await asset.load(.duration).seconds
                    guard duration.isFinite, duration > 0,
                          let track = try await asset.loadTracks(withMediaType: .video).first else {
                        throw LibraryError.unreadable
                    }
                    let geometry = try await VideoGeometry.load(track)
                    let nominalFPS = Double((try? await track.load(.nominalFrameRate)) ?? 0)
                    let frameRate = VideoTimecode.nominalRate(nominalFPS)
                    try Task.checkCancellation()
                    library.updateMetadata(entry.id, duration: duration, size: geometry.size, frameRate: frameRate)
                    var updated = entry
                    updated.duration = duration
                    updated.videoSize = geometry.size
                    updated.frameRate = frameRate
                    detail.stringValue = details(updated)
                    if image.image == nil {
                        let generator = AVAssetImageGenerator(asset: asset)
                        generator.appliesPreferredTrackTransform = true
                        generator.maximumSize = CGSize(width: 280, height: 160)
                        let frame = try await generator.image(at: CMTime(seconds: min(1, duration / 2), preferredTimescale: 600))
                        try Task.checkCancellation()
                        let thumbnail = NSImage(cgImage: frame.image, size: .zero)
                        image.image = thumbnail
                        thumbnails[entry.id] = (entry.fingerprint, thumbnail)
                    }
                } catch {
                    if !Task.isCancelled { detail.stringValue = L10n.text("history.recording.unavailable") }
                }
            }
        }
    }

    private func details(_ entry: RecordingEntry) -> String {
        let date = historyTimestamp(entry.recordedAt)
        guard let duration = entry.duration, duration.isFinite, let frameRate = entry.frameRate else {
            return L10n.text("history.recording.loading", ["date": date])
        }
        return "\(VideoTimecode.format(duration, frameRate: frameRate))  ·  \(date)"
    }
}
