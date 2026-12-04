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
final class LibraryWindow: NSWindowController {
    private let library: RecordingLibrary
    private let onOpen: (URL) -> Void
    private let list = HistoryTable(rowHeight: 108, spacing: 10, topInset: 8)
    private let status = NSTextField(wrappingLabelWithString: "")
    private var items: [UUID: RecordingLibrary.HistoryItem] = [:]
    private var refreshTask: Task<Void, Never>?
    private var openTask: Task<Void, Never>?
    private var actionIssue: String?
    private let thumbnails = NSCache<NSUUID, Preview>()
    private var pending: [UUID: PreviewRequest] = [:]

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
        let window = makeHistoryWindow(L10n.text("history.recording.title"))
        super.init(window: window)

        let hint = NSTextField(labelWithString: L10n.text("history.recording.drop"))
        hint.textColor = .secondaryLabelColor
        let importButton = Kap2ActionButton(title: L10n.text("menu.openVideo"), target: self, action: #selector(chooseFiles))
        let header = NSStackView(views: [hint, NSView(), importButton])
        header.spacing = 12
        let windowInset: CGFloat = 16
        thumbnails.countLimit = 64
        list.bindRow = { [weak self] id, reused in self?.bindRow(id, reused: reused) }
        list.onVisibleRows = { [weak self] ids in self?.loadPreviews(ids) }
        list.onShortcut = { [weak self] id, event in
            guard let self, DesktopShortcut.accept.matches(event) else { return false }
            openRecording(id)
            return true
        }
        window.historyTable = list
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 2
        updateStatus()
        let content = NSStackView(views: [header, list, status])
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        let root = FileDropView()
        root.onDrop = { [weak self] urls in self?.importFiles(urls) }
        root.addSubview(content)
        window.contentView = root
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: windowInset),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -windowInset),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: windowInset),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -windowInset),
            header.widthAnchor.constraint(equalTo: content.widthAnchor),
            list.widthAnchor.constraint(equalTo: content.widthAnchor),
            list.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
            status.widthAnchor.constraint(equalTo: content.widthAnchor)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(libraryChanged),
            name: RecordingLibrary.changed, object: library)
        NotificationCenter.default.addObserver(self, selector: #selector(updateStatus),
            name: RecordingLibrary.issue, object: library)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosing),
            name: NSWindow.willCloseNotification, object: window)
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        if window?.isVisible == false {
            actionIssue = nil
            updateStatus()
            list.showLoading()
        }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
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

    @objc private func openEntry(_ sender: NSButton) {
        guard let value = sender.identifier?.rawValue, let id = UUID(uuidString: value) else { return }
        openRecording(id)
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
        loadPreviews([])
        do { try library.flush() } catch { library.report(error) }
    }

    @objc private func refresh() {
        guard window?.isVisible == true, refreshTask == nil else { return }
        refreshTask = Task { [weak self, library] in
            guard let rows = await library.refreshHistory(), !Task.isCancelled, let self else { return }
            refreshTask = nil
            var seen = Set<UUID>()
            let uniqueRows = rows.filter { seen.insert($0.entry.id).inserted }
            items = Dictionary(uniqueKeysWithValues: uniqueRows.map { ($0.entry.id, $0) })
            list.update(uniqueRows.map { $0.entry.id }, emptyMessage: L10n.text("history.recording.empty"))
            updateStatus()
        }
    }

    private func bindRow(_ id: UUID, reused: HistoryRow?) -> HistoryRow? {
        guard let item = items[id] else { return nil }
        let entry = item.entry
        let row = reused as? RecordingHistoryRow ?? RecordingHistoryRow(id, target: self, action: #selector(openEntry(_:)))
        let name = item.url.lastPathComponent
        let preview = thumbnails.object(forKey: id as NSUUID).flatMap { cached in
            cached.source == PreviewSource(url: item.url, fingerprint: entry.fingerprint) ? cached : nil
        }
        let date = historyTimestamp(entry.recordedAt)
        let detail: String
        if let duration = preview?.media?.duration ?? entry.duration, duration.isFinite,
           let rate = preview?.media?.frameRate ?? entry.frameRate {
            detail = "\(VideoTimecode.format(duration, frameRate: rate))  ·  \(date)"
        } else if preview != nil {
            detail = L10n.text("history.recording.unavailable")
        } else {
            detail = L10n.text("history.recording.loading", ["date": date])
        }
        row.configure(id: id, title: name, detail: detail, image: preview?.image)
        return row
    }

    private func loadPreviews(_ ids: [UUID]) {
        let ids = window?.isVisible == true ? ids : []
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
            let task = Task { [weak self] in
                let media = await Self.loadPreview(source.url)
                guard !Task.isCancelled, let self, pending[id]?.id == token else { return }
                pending[id] = nil
                thumbnails.setObject(Preview(source: source, media: media), forKey: id as NSUUID)
                if let media, let size = media.size {
                    library.updateMetadata(id, duration: media.duration, size: size, frameRate: media.frameRate,
                                           matching: source.fingerprint)
                }
                list.refresh(id)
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
        generator.maximumSize = CGSize(width: 280, height: 160)
        let frame = try? await generator.image(at: CMTime(seconds: min(1, duration / 2), preferredTimescale: 600)).image
        return PreviewMedia(duration: duration, frameRate: rate, size: size, frame: frame)
    }
}

@MainActor
private final class RecordingHistoryRow: HistoryRow {
    private let thumbnail = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let edit = Kap2ActionButton()

    init(_ id: UUID, target: AnyObject, action: Selector) {
        super.init(id)
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = 10
        thumbnail.layer?.masksToBounds = true
        thumbnail.layer?.backgroundColor = NSColor.black.cgColor
        title.lineBreakMode = .byTruncatingMiddle
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: 11)
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 8
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        edit.title = L10n.text("common.edit")
        edit.target = target
        edit.action = action
        edit.toolTip = DesktopShortcut.accept.tooltip(edit.title)
        edit.setContentCompressionResistancePriority(.required, for: .horizontal)
        orientation = .horizontal
        spacing = 14
        alignment = .centerY
        edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        setViews([thumbnail, labels], in: .leading)
        setViews([edit], in: .trailing)
        style(cornerRadius: 18)
        NSLayoutConstraint.activate([
            thumbnail.widthAnchor.constraint(equalToConstant: 140),
            thumbnail.heightAnchor.constraint(equalToConstant: 80)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(id: UUID, title: String, detail: String, image: NSImage?) {
        entryID = id
        self.title.stringValue = title
        self.detail.stringValue = detail
        thumbnail.image = image
        edit.identifier = NSUserInterfaceItemIdentifier(id.uuidString)
        edit.setAccessibilityLabel(L10n.text("history.recording.editNamed", ["filename": title]))
        setAccessibilityLabel(title)
    }
}
