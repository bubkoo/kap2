import AppKit
import AVFoundation

@MainActor
final class Editor: NSWindowController {
    var onShowHistory: (() -> Void)?
    var onImport: (([URL]) -> Void)?
    private let library = RecordingLibrary.shared
    private var entryID: UUID?
    private var restoring = false
    private let player = AVPlayer()
    private let preview = CropPreview(frame: .zero)
    private let cropStatus = NSTextField(labelWithString: "Full Frame")
    private var videoSize = CGSize.zero
    private var crop: CGRect?
    private let timeline = EditorTimeline(frame: .zero)
    private let playback = NSButton()
    private let position = NSTextField(labelWithString: "0:00.00")
    private let selection = NSTextField(labelWithString: "")
    private let hoverPreview = HoverPreviewStack()
    private let hoverImage = NSImageView()
    private let hoverTime = NSTextField(labelWithString: "")
    private var hoverGenerator: AVAssetImageGenerator?
    private var hoverTask: Task<Void, Never>?
    private let formatPicker = NSSegmentedControl(labels: ["MP4", "GIF"], trackingMode: .selectOne, target: nil, action: nil)
    private let exportButton = NSButton()
    private weak var gifSettingsRow: NSView?
    private weak var resultRow: NSView?
    private let resultActions = NSStackView()
    private var result: URL?
    private let cancelExport = NSButton()
    private let exportStatus = NSTextField(labelWithString: "")
    private let gifSize = NSPopUpButton()
    private let gifFPS = NSPopUpButton()
    private let gifEstimate = NSTextField(labelWithString: "Loading…")
    private let gifSizes = [240, 360, 480, 720, 1080]
    private let gifFrameRates = [6, 8, 12, 16, 20, 25]
    private var estimateTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var selectingDestination = false
    private var source: URL?
    private var duration = 0.0
    private var playbackObserver: Any?

    init() {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 760, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        window.title = "Kap2 · Editor"
        window.minSize = NSSize(width: 480, height: 520)
        window.backgroundColor = .windowBackgroundColor
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.center()

        preview.playerLayer.player = player
        preview.onChange = { [weak self] crop in
            guard let self else { return }
            showHoverFrame(at: nil)
            self.crop = crop
            let size = crop?.size ?? videoSize
            cropStatus.stringValue = size.width > 0
                ? "Crop  \(Int(size.width)) × \(Int(size.height)) px"
                : "Crop"
            scheduleGIFEstimate()
            persistEdits()
        }
        let cropControls = NSStackView(views: [
            cropStatus,
            NSButton(title: "Reset Crop", target: self, action: #selector(resetCrop))
        ])
        cropControls.spacing = 10

        playback.target = self
        playback.action = #selector(togglePlayback)
        updatePlaybackButton()
        position.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        selection.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        selection.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let playbackRow = NSStackView(views: [playback, position, spacer, NSButton(title: "Recording History", target: self, action: #selector(showHistory)), selection])
        playbackRow.spacing = 10

        formatPicker.selectedSegment = 0
        formatPicker.setAccessibilityLabel("Export Format")
        formatPicker.target = self
        formatPicker.action = #selector(formatChanged)
        exportButton.title = "Export MP4"
        exportButton.bezelStyle = .rounded
        exportButton.keyEquivalent = ""
        exportButton.target = self
        exportButton.action = #selector(saveSelectedFormat)
        cancelExport.title = "Cancel"
        cancelExport.target = self
        cancelExport.action = #selector(cancel)
        let exportRow = NSStackView(views: [formatPicker, exportButton, cancelExport])
        exportRow.spacing = 8
        exportStatus.maximumNumberOfLines = 2
        exportStatus.lineBreakMode = .byTruncatingMiddle
        exportStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        resultActions.addArrangedSubview(NSButton(title: "Copy File", target: self, action: #selector(copyResult)))
        resultActions.addArrangedSubview(NSButton(title: "Open Video", target: self, action: #selector(openResult)))
        resultActions.spacing = 8
        let resultRow = NSStackView(views: [exportStatus, resultActions])
        resultRow.spacing = 10

        gifSize.addItems(withTitles: gifSizes.map { "\($0) px" })
        gifSize.selectItem(at: gifSizes.firstIndex(of: 720) ?? 0)
        gifSize.setAccessibilityLabel("GIF Longest Side")
        gifFPS.addItems(withTitles: gifFrameRates.map { "\($0) fps" })
        gifFPS.selectItem(at: gifFrameRates.firstIndex(of: 12) ?? 0)
        gifFPS.setAccessibilityLabel("GIF Frame Rate")
        for popup in [gifSize, gifFPS] {
            popup.target = self
            popup.action = #selector(gifSettingsChanged)
        }
        let gifOptions = NSStackView(views: [
            NSTextField(labelWithString: "GIF Longest Side"), gifSize,
            NSTextField(labelWithString: "Frame Rate"), gifFPS
        ])
        gifOptions.alignment = .centerY
        gifOptions.spacing = 8
        gifEstimate.textColor = .secondaryLabelColor
        gifEstimate.maximumNumberOfLines = 2
        let gifSettingsRow = NSStackView(views: [gifOptions, gifEstimate])
        gifSettingsRow.orientation = .vertical
        gifSettingsRow.alignment = .leading
        gifSettingsRow.spacing = 4
        let exportControls = NSStackView(views: [exportRow, gifSettingsRow, resultRow])
        exportControls.orientation = .vertical
        exportControls.alignment = .leading
        exportControls.spacing = 7
        self.gifSettingsRow = gifSettingsRow
        self.resultRow = resultRow

        let controls = Kap2SurfaceStack(views: [playbackRow, timeline, cropControls, exportControls])
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 8
        controls.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        controls.style(cornerRadius: 20)

        let content = NSStackView(views: [preview, controls])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        let root = FileDropView()
        root.onDrop = { [weak self] urls in self?.onImport?(urls) }
        root.addSubview(content)
        window.contentView = root
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            preview.widthAnchor.constraint(equalTo: content.widthAnchor),
            preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            controls.widthAnchor.constraint(equalTo: content.widthAnchor)
        ])
        NSLayoutConstraint.activate([
            playbackRow.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -32),
            timeline.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -32),
            timeline.heightAnchor.constraint(equalToConstant: 32),
            exportControls.widthAnchor.constraint(lessThanOrEqualTo: controls.widthAnchor, constant: -32),
            resultRow.widthAnchor.constraint(lessThanOrEqualTo: exportControls.widthAnchor)
        ])
        timeline.onEdit = { [weak self] part, seconds in self?.editTimeline(part, seconds: seconds) }
        timeline.onHover = { [weak self] seconds in self?.showHoverFrame(at: seconds) }
        setupHoverPreview()
        refreshExportActions()
        playbackObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 15), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, let item = self.player.currentItem else { return }
                if self.timeline.draggedPart == nil { self.setPosition(time.seconds) }
                if self.player.rate != 0, time >= item.forwardPlaybackEndTime {
                    self.player.pause()
                }
                self.updatePlaybackButton()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosing),
                                               name: NSWindow.willCloseNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowLostFocus),
                                               name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(libraryIssue),
                                               name: RecordingLibrary.issue, object: library)
    }

    required init?(coder: NSCoder) { nil }

    func showRecording(_ url: URL) {
        persistEdits()
        do { try library.flush() } catch { library.report(error) }
        let entry: RecordingEntry
        do {
            entry = try library.register(url)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not open video"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return
        }
        restoring = true
        entryID = entry.id
        let saved = library.settings(entry.id)
        window?.title = "Kap2 · \(url.lastPathComponent)"
        estimateTask?.cancel()
        showHoverFrame(at: nil)
        hoverGenerator = nil
        result = nil
        gifEstimate.stringValue = "Loading…"
        videoSize = .zero
        duration = 0
        preview.setVideoSize(.zero)
        source = url
        exportStatus.stringValue = library.lastError ?? (exportTask == nil ? "" : "Finishing the previous export…")
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        player.pause()
        player.replaceCurrentItem(with: item)
        refreshExportActions()
        timeline.reset(duration: 0)
        setPosition(0)
        selection.stringValue = "Loading…"
        updatePlaybackButton()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)

        Task {
            do {
                let length = try await asset.load(.duration).seconds
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    if player.currentItem === item { selection.stringValue = "Could not load the video track" }
                    return
                }
                let geometry = try await VideoGeometry.load(track)
                guard player.currentItem === item else { return }
                guard length.isFinite, length > 0 else {
                    selection.stringValue = "Invalid video duration"
                    return
                }
                videoSize = geometry.size
                preview.setVideoSize(videoSize)
                duration = length
                timeline.reset(duration: length, start: saved.start, end: saved.end)
                preview.restoreCrop(saved.crop)
                formatPicker.selectedSegment = saved.format == "gif" ? 1 : 0
                gifSize.selectItem(at: gifSizes.firstIndex(of: saved.gifSide) ?? gifSizes.firstIndex(of: 720)!)
                gifFPS.selectItem(at: gifFrameRates.firstIndex(of: saved.gifFPS) ?? gifFrameRates.firstIndex(of: 12)!)
                restoring = false
                library.updateMetadata(entry.id, duration: length, size: videoSize)
                setPosition(timeline.start)
                seek(to: timeline.start)
                persistEdits()
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 320, height: 180)
                generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
                generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
                hoverGenerator = generator
                updateRange()
                updatePlaybackButton()
                scheduleGIFEstimate()
                refreshExportActions()
            } catch {
                if player.currentItem === item {
                    selection.stringValue = "Could not load video"
                }
            }
        }
    }

    @objc private func showHistory() { onShowHistory?() }

    @objc private func libraryIssue() {
        exportStatus.stringValue = library.lastError ?? ""
        refreshExportActions()
    }

    private func persistEdits() {
        guard !restoring, duration > 0, let entryID else { return }
        library.updateSettings(entryID, EditSettings(start: timeline.start, end: timeline.end, crop: crop,
            format: selectedFormat.rawValue, gifSide: gifSettings.longestSide, gifFPS: gifSettings.fps))
    }

    @objc private func resetCrop() { preview.resetCrop() }

    private var gifSettings: GIFSettings {
        GIFSettings(longestSide: gifSizes[gifSize.indexOfSelectedItem],
                    fps: gifFrameRates[gifFPS.indexOfSelectedItem])
    }

    @objc private func gifSettingsChanged() {
        scheduleGIFEstimate()
        persistEdits()
    }

    private func scheduleGIFEstimate() {
        let previous = estimateTask
        previous?.cancel()
        guard !restoring, selectedFormat == .gif, let source, duration > 0, window?.isVisible == true else { return }
        let range = CMTimeRange(start: time(timeline.start), end: time(timeline.end))
        let crop = crop
        let settings = gifSettings
        gifEstimate.stringValue = "Estimating GIF size…"
        let debounceUntil = ContinuousClock.now.advanced(by: .milliseconds(240))
        estimateTask = Task { [weak self] in
            await previous?.value
            do {
                try Task.checkCancellation()
                try await Task.sleep(until: debounceUntil, clock: .continuous)
                try Task.checkCancellation()
                let bytes = try await VideoExport.estimateGIF(source: source, range: range, settings: settings, crop: crop)
                try Task.checkCancellation()
                let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                self?.gifEstimate.stringValue = "GIF ≈ \(formatted)"
            } catch {
                guard !Task.isCancelled else { return }
                self?.gifEstimate.stringValue = "Estimate unavailable. Adjust the GIF settings to try again."
            }
        }
    }

    private var selectedFormat: VideoExport { formatPicker.selectedSegment == 1 ? .gif : .mp4 }

    @objc private func formatChanged() {
        refreshExportActions()
        scheduleGIFEstimate()
        persistEdits()
    }

    @objc private func saveSelectedFormat() { save(selectedFormat) }

    @objc private func copyResult() {
        guard let result else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        exportStatus.stringValue = pasteboard.writeObjects([result as NSURL])
            ? "Copied \(result.lastPathComponent)" : "Could not copy the file"
    }

    @objc private func openResult() {
        guard let result else { return }
        if !NSWorkspace.shared.open(result) { exportStatus.stringValue = "Could not open the exported file" }
    }

    @objc private func cancel() {
        exportTask?.cancel()
        cancelExport.isEnabled = false
        exportStatus.stringValue = "Canceling…"
    }

    private func refreshExportActions() {
        let canExport = duration > 0 && exportTask == nil && !selectingDestination
        formatPicker.isEnabled = duration > 0
        gifSize.isEnabled = duration > 0
        gifFPS.isEnabled = duration > 0
        exportButton.isEnabled = canExport
        exportButton.title = "Export \(selectedFormat.rawValue.uppercased())"
        gifSettingsRow?.isHidden = selectedFormat != .gif
        resultActions.isHidden = result == nil
        resultRow?.isHidden = exportStatus.stringValue.isEmpty
        cancelExport.isHidden = exportTask == nil
        cancelExport.isEnabled = exportTask != nil
    }

    private func save(_ format: VideoExport) {
        guard let source, let window, duration > 0, exportTask == nil, !selectingDestination else { return }
        let range = CMTimeRange(start: time(timeline.start), end: time(timeline.end))
        let crop = crop
        let settings = gifSettings
        showHoverFrame(at: nil)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-edited." + format.rawValue
        selectingDestination = true
        refreshExportActions()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.selectingDestination = false
            if response == .OK, self.source == source, let destination = panel.url {
                self.export(format, source: source, destination: destination, range: range, settings: settings, crop: crop)
            }
            self.refreshExportActions()
        }
    }

    private func export(_ format: VideoExport, source: URL, destination: URL, range: CMTimeRange, settings: GIFSettings, crop: CGRect?) {
        result = nil
        exportStatus.stringValue = "Exporting \(format.rawValue.uppercased())…"
        exportTask = Task {
            defer {
                exportTask = nil
                if self.source != source { exportStatus.stringValue = library.lastError ?? "" }
                refreshExportActions()
            }
            do {
                try await format.write(source: source, destination: destination, range: range, gifSettings: settings, crop: crop)
                guard self.source == source else { return }
                result = destination
                exportStatus.stringValue = "Exported \(destination.lastPathComponent)"
            } catch {
                guard self.source == source else { return }
                exportStatus.stringValue = Task.isCancelled ? "Export canceled" : "Export failed. \(error.localizedDescription)"
            }
        }
    }

    private func setupHoverPreview() {
        hoverPreview.orientation = .vertical
        hoverPreview.spacing = 4
        hoverPreview.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        hoverPreview.style(cornerRadius: 12, floating: true)
        hoverPreview.translatesAutoresizingMaskIntoConstraints = false
        hoverImage.imageScaling = .scaleProportionallyUpOrDown
        hoverTime.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        hoverPreview.addArrangedSubview(hoverImage)
        hoverPreview.addArrangedSubview(hoverTime)
        hoverPreview.isHidden = true
        preview.addSubview(hoverPreview, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            hoverPreview.trailingAnchor.constraint(equalTo: preview.trailingAnchor, constant: -12),
            hoverPreview.bottomAnchor.constraint(equalTo: preview.bottomAnchor, constant: -12),
            hoverImage.widthAnchor.constraint(equalToConstant: 160),
            hoverImage.heightAnchor.constraint(equalToConstant: 90)
        ])
    }

    private func showHoverFrame(at seconds: Double?) {
        let previous = hoverTask
        previous?.cancel()
        hoverGenerator?.cancelAllCGImageGeneration()
        guard let seconds, let generator = hoverGenerator else {
            hoverPreview.isHidden = true
            hoverTask = nil
            return
        }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(45))
        hoverTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
                let target = min(seconds, max(0, duration - 1.0 / 60_000))
                let frame = try await generator.image(at: time(target))
                try Task.checkCancellation()
                hoverImage.image = NSImage(cgImage: frame.image, size: .zero)
                hoverTime.stringValue = timestamp(seconds)
                hoverPreview.isHidden = false
            } catch {
                if !Task.isCancelled { hoverPreview.isHidden = true }
            }
        }
    }

    @objc private func windowLostFocus() { showHoverFrame(at: nil) }

    @objc private func windowClosing() {
        persistEdits()
        do { try library.flush() } catch { library.report(error) }
        estimateTask?.cancel()
        showHoverFrame(at: nil)
        player.pause()
        updatePlaybackButton()
    }

    private func setPosition(_ seconds: Double) {
        guard seconds.isFinite else { return }
        timeline.position = seconds
        position.stringValue = timestamp(seconds)
    }

    private func editTimeline(_ part: EditorTimeline.Part, seconds: Double) {
        player.pause()
        updatePlaybackButton()
        if part != .playhead {
            updateRange()
            scheduleGIFEstimate()
            persistEdits()
        }
        setPosition(seconds)
        seek(to: seconds)
    }

    private func updateRange() {
        selection.stringValue = "\(timestamp(timeline.start)) – \(timestamp(timeline.end))"
        player.currentItem?.forwardPlaybackEndTime = time(timeline.end)
    }

    private func updatePlaybackButton() {
        let playing = player.rate != 0
        let title = playing ? "Pause" : "Play Selection"
        playback.image = NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: title)
        playback.imagePosition = .imageOnly
        playback.setAccessibilityLabel(title)
        playback.isEnabled = duration > 0
    }

    @objc private func togglePlayback() {
        guard duration > 0 else { return }
        if player.rate != 0 {
            player.pause()
            updatePlaybackButton()
            return
        }
        let current = player.currentTime().seconds
        if !current.isFinite || current < timeline.start || current >= timeline.end - 0.02 {
            player.seek(to: time(timeline.start), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.play()
        updatePlaybackButton()
    }

    private func seek(to seconds: Double) {
        player.seek(to: time(seconds), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 60_000)
    }

    private func timestamp(_ seconds: Double) -> String {
        let centiseconds = seconds.isFinite ? Int(max(0, seconds) * 100) : 0
        return String(format: "%d:%02d.%02d", centiseconds / 6000, centiseconds / 100 % 60, centiseconds % 100)
    }
}

@MainActor
private final class HoverPreviewStack: Kap2SurfaceStack {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class EditorTimeline: NSView {
    enum Part {
        case start, end, playhead
    }

    var onEdit: ((Part, Double) -> Void)?
    var onHover: ((Double?) -> Void)?
    private(set) var start = 0.0
    private(set) var end = 0.0
    private(set) var draggedPart: Part?
    var position = 0.0 { didSet { needsDisplay = true } }
    private var duration = 0.0
    private var tracking: NSTrackingArea?
    private var dragOffset = 0.0
    private let inset = 10.0
    private var accent: NSColor {
        effectiveAppearance.kap2IsDark
            ? NSColor(calibratedRed: 0.74, green: 0.66, blue: 1, alpha: 1)
            : NSColor(calibratedRed: 0.43, green: 0.31, blue: 0.86, alpha: 1)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool { duration > 0 }

    func reset(duration: Double, start proposedStart: Double = 0, end proposedEnd: Double? = nil) {
        self.duration = duration
        let minimum = min(duration, 0.05)
        start = proposedStart.isFinite ? min(max(0, proposedStart), max(0, duration - minimum)) : 0
        let requestedEnd = proposedEnd ?? duration
        end = requestedEnd.isFinite ? min(duration, max(start + minimum, requestedEnd)) : duration
        position = start
        draggedPart = nil
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Playback and trim timeline")
        setAccessibilityHelp("Use Left and Right to seek. Hold Option to adjust the start, or Shift to adjust the end.")
    }

    override func accessibilityValue() -> Any? { position }
    override func accessibilityPerformIncrement() -> Bool { move(.playhead, direction: 1) }
    override func accessibilityPerformDecrement() -> Bool { move(.playhead, direction: -1) }

    override func draw(_ dirtyRect: NSRect) {
        let middle = bounds.midY
        let track = CGRect(x: inset, y: middle - 8, width: trackWidth, height: 16)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: 8, yRadius: 8).fill()
        guard duration > 0 else { return }

        let selection = CGRect(x: x(start), y: middle - 8, width: x(end) - x(start), height: 16)
        accent.withAlphaComponent(0.30).setFill()
        NSBezierPath(roundedRect: selection, xRadius: 6, yRadius: 6).fill()

        NSColor.labelColor.setFill()
        let cursor = CGRect(x: x(position) - 1, y: middle - 12, width: 2, height: 24)
        NSBezierPath(roundedRect: cursor, xRadius: 1, yRadius: 1).fill()
        // Draw the handles over the playhead so both range endpoints stay visible.
        for center in [x(start), x(end)] {
            let handle = CGRect(x: center - 5, y: middle - 10, width: 10, height: 20)
            accent.setFill()
            NSBezierPath(roundedRect: handle, xRadius: 4, yRadius: 4).fill()
            (effectiveAppearance.kap2IsDark ? NSColor.black : .white).withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: CGRect(x: center - 0.75, y: middle - 4, width: 1.5, height: 8),
                         xRadius: 0.75, yRadius: 0.75).fill()
        }
        if window?.firstResponder === self {
            accent.withAlphaComponent(0.8).setStroke()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).stroke()
        }
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .enabledDuringMouseDrag],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        guard duration > 0, draggedPart == nil else { return }
        onHover?(seconds(at: localX(event)))
    }

    override func mouseExited(with event: NSEvent) { onHover?(nil) }

    override func mouseDown(with event: NSEvent) {
        guard duration > 0 else { return }
        window?.makeFirstResponder(self)
        onHover?(nil)
        let point = localX(event)
        let startDistance = abs(point - x(start))
        let endDistance = abs(point - x(end))
        if min(startDistance, endDistance) <= 7 {
            if startDistance == endDistance {
                draggedPart = point < x(start) ? .start : .end
            } else {
                draggedPart = startDistance < endDistance ? .start : .end
            }
            dragOffset = point - x(draggedPart == .start ? start : end)
        } else {
            draggedPart = .playhead
            dragOffset = 0
            edit(.playhead, to: seconds(at: point))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let draggedPart else { return }
        edit(draggedPart, to: seconds(at: localX(event) - dragOffset))
    }

    override func mouseUp(with event: NSEvent) {
        draggedPart = nil
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            mouseMoved(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let key = event.charactersIgnoringModifiers,
              key == "\u{f702}" || key == "\u{f703}" else {
            super.keyDown(with: event)
            return
        }
        let part: Part = event.modifierFlags.contains(.option) ? .start
            : event.modifierFlags.contains(.shift) ? .end : .playhead
        _ = move(part, direction: key == "\u{f702}" ? -1 : 1)
    }

    private var trackWidth: CGFloat { max(1, bounds.width - 2 * inset) }
    private func x(_ seconds: Double) -> CGFloat { inset + trackWidth * min(1, max(0, seconds / duration)) }
    private func seconds(at x: CGFloat) -> Double { duration * min(1, max(0, (x - inset) / trackWidth)) }
    private func localX(_ event: NSEvent) -> CGFloat { convert(event.locationInWindow, from: nil).x }

    private func move(_ part: Part, direction: Double) -> Bool {
        guard duration > 0 else { return false }
        let value: Double
        switch part {
        case .start: value = start
        case .end: value = end
        case .playhead: value = position
        }
        onHover?(nil)
        edit(part, to: min(duration, max(0, value + direction * min(0.1, duration / 20))))
        return true
    }

    private func edit(_ part: Part, to seconds: Double) {
        let minimum = min(duration, 0.05)
        switch part {
        case .start:
            start = min(seconds, max(0, end - minimum))
            position = start
        case .end:
            end = max(seconds, min(duration, start + minimum))
            position = end
        case .playhead:
            position = seconds
        }
        onEdit?(part, position)
    }
}
