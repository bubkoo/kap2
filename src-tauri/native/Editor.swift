import AppKit
import AVFoundation

@MainActor
final class Editor: NSWindowController {
    private let player = AVPlayer()
    private let preview = CropPreview(frame: .zero)
    private let cropStatus = NSTextField(labelWithString: "全画面")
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
    private let gifEstimate = NSTextField(labelWithString: "正在加载…")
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
        window.title = "Kap2 · 编辑录制"
        window.minSize = NSSize(width: 480, height: 520)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 1)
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
                ? "画面裁切  \(Int(size.width)) × \(Int(size.height)) px"
                : "画面裁切"
            scheduleGIFEstimate()
        }
        let cropControls = NSStackView(views: [
            cropStatus,
            NSButton(title: "恢复全画面", target: self, action: #selector(resetCrop))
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
        let playbackRow = NSStackView(views: [playback, position, spacer, selection])
        playbackRow.spacing = 10

        formatPicker.selectedSegment = 0
        formatPicker.setAccessibilityLabel("导出格式")
        formatPicker.target = self
        formatPicker.action = #selector(formatChanged)
        exportButton.title = "导出 MP4"
        exportButton.bezelStyle = .rounded
        exportButton.keyEquivalent = ""
        exportButton.target = self
        exportButton.action = #selector(saveSelectedFormat)
        cancelExport.title = "取消"
        cancelExport.target = self
        cancelExport.action = #selector(cancel)
        let exportRow = NSStackView(views: [formatPicker, exportButton, cancelExport])
        exportRow.spacing = 8
        exportStatus.maximumNumberOfLines = 2
        exportStatus.lineBreakMode = .byTruncatingMiddle
        exportStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        resultActions.addArrangedSubview(NSButton(title: "复制文件", target: self, action: #selector(copyResult)))
        resultActions.addArrangedSubview(NSButton(title: "打开成片", target: self, action: #selector(openResult)))
        resultActions.spacing = 8
        let resultRow = NSStackView(views: [exportStatus, resultActions])
        resultRow.spacing = 10

        gifSize.addItems(withTitles: gifSizes.map { "\($0) px" })
        gifSize.selectItem(at: gifSizes.firstIndex(of: 720) ?? 0)
        gifSize.setAccessibilityLabel("GIF 最长边")
        gifFPS.addItems(withTitles: gifFrameRates.map { "\($0) fps" })
        gifFPS.selectItem(at: gifFrameRates.firstIndex(of: 12) ?? 0)
        gifFPS.setAccessibilityLabel("GIF 帧率")
        for popup in [gifSize, gifFPS] {
            popup.target = self
            popup.action = #selector(gifSettingsChanged)
        }
        let gifOptions = NSStackView(views: [
            NSTextField(labelWithString: "GIF 最长边"), gifSize,
            NSTextField(labelWithString: "帧率"), gifFPS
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

        let controls = NSStackView(views: [playbackRow, timeline, cropControls, exportControls])
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 8
        controls.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        controls.wantsLayer = true
        controls.layer?.backgroundColor = NSColor(calibratedWhite: 0.15, alpha: 1).cgColor
        controls.layer?.cornerRadius = 20

        let content = NSStackView(views: [preview, controls])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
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
    }

    required init?(coder: NSCoder) { nil }

    func showRecording(_ url: URL) {
        estimateTask?.cancel()
        showHoverFrame(at: nil)
        hoverGenerator = nil
        result = nil
        gifEstimate.stringValue = "正在加载…"
        videoSize = .zero
        duration = 0
        preview.setVideoSize(.zero)
        source = url
        exportStatus.stringValue = ""
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        player.pause()
        player.replaceCurrentItem(with: item)
        refreshExportActions()
        timeline.reset(duration: 0)
        setPosition(0)
        selection.stringValue = "正在加载…"
        updatePlaybackButton()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)

        Task {
            do {
                let length = try await asset.load(.duration).seconds
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    if player.currentItem === item { selection.stringValue = "无法加载视频画面" }
                    return
                }
                let geometry = try await VideoGeometry.load(track)
                guard player.currentItem === item else { return }
                guard length.isFinite, length > 0 else {
                    selection.stringValue = "视频时长无效"
                    return
                }
                videoSize = geometry.size
                preview.setVideoSize(videoSize)
                duration = length
                timeline.reset(duration: length)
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
                    selection.stringValue = "无法加载视频"
                }
            }
        }
    }

    @objc private func resetCrop() { preview.resetCrop() }

    private var gifSettings: GIFSettings {
        GIFSettings(longestSide: gifSizes[gifSize.indexOfSelectedItem],
                    fps: gifFrameRates[gifFPS.indexOfSelectedItem])
    }

    @objc private func gifSettingsChanged() {
        scheduleGIFEstimate()
    }

    private func scheduleGIFEstimate() {
        let previous = estimateTask
        previous?.cancel()
        guard selectedFormat == .gif, let source, duration > 0, window?.isVisible == true else { return }
        let range = CMTimeRange(start: time(timeline.start), end: time(timeline.end))
        let crop = crop
        let settings = gifSettings
        gifEstimate.stringValue = "正在预估 GIF…"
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
                self?.gifEstimate.stringValue = "GIF 约 \(formatted)"
            } catch {
                guard !Task.isCancelled else { return }
                self?.gifEstimate.stringValue = "暂时无法预估 GIF，调整设置后重试。"
            }
        }
    }

    private var selectedFormat: VideoExport { formatPicker.selectedSegment == 1 ? .gif : .mp4 }

    @objc private func formatChanged() {
        refreshExportActions()
        scheduleGIFEstimate()
    }

    @objc private func saveSelectedFormat() { save(selectedFormat) }

    @objc private func copyResult() {
        guard let result else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        exportStatus.stringValue = pasteboard.writeObjects([result as NSURL])
            ? "已复制 \(result.lastPathComponent)" : "无法复制文件"
    }

    @objc private func openResult() {
        guard let result else { return }
        if !NSWorkspace.shared.open(result) { exportStatus.stringValue = "无法打开成片" }
    }

    @objc private func cancel() {
        exportTask?.cancel()
        cancelExport.isEnabled = false
        exportStatus.stringValue = "正在取消…"
    }

    private func refreshExportActions() {
        let canExport = duration > 0 && exportTask == nil && !selectingDestination
        exportButton.isEnabled = canExport
        exportButton.title = "导出 \(selectedFormat.rawValue.uppercased())"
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
        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-剪辑." + format.rawValue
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
        exportStatus.stringValue = "正在导出 \(format.rawValue.uppercased())…"
        exportTask = Task {
            defer {
                exportTask = nil
                refreshExportActions()
            }
            do {
                try await format.write(source: source, destination: destination, range: range, gifSettings: settings, crop: crop)
                guard self.source == source else { return }
                result = destination
                exportStatus.stringValue = "已导出 \(destination.lastPathComponent)"
            } catch {
                guard self.source == source else { return }
                exportStatus.stringValue = Task.isCancelled ? "已取消导出" : "导出失败：\(error.localizedDescription)"
            }
        }
    }

    private func setupHoverPreview() {
        hoverPreview.orientation = .vertical
        hoverPreview.spacing = 4
        hoverPreview.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        hoverPreview.wantsLayer = true
        hoverPreview.layer?.backgroundColor = NSColor(calibratedWhite: 0.10, alpha: 0.97).cgColor
        hoverPreview.layer?.cornerRadius = 12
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
        let title = playing ? "暂停" : "播放选区"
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
private final class HoverPreviewStack: NSStackView {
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
    private let accent = NSColor(calibratedRed: 0.71, green: 0.61, blue: 1, alpha: 1)

    override var acceptsFirstResponder: Bool { duration > 0 }

    func reset(duration: Double) {
        self.duration = duration
        start = 0
        end = duration
        position = 0
        draggedPart = nil
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("播放与裁剪时间轴")
        setAccessibilityHelp("左右方向键定位。按住 Option 调整起点，按住 Shift 调整终点。")
    }

    override func accessibilityValue() -> Any? { position }
    override func accessibilityPerformIncrement() -> Bool { move(.playhead, direction: 1) }
    override func accessibilityPerformDecrement() -> Bool { move(.playhead, direction: -1) }

    override func draw(_ dirtyRect: NSRect) {
        let middle = bounds.midY
        let track = CGRect(x: inset, y: middle - 8, width: trackWidth, height: 16)
        NSColor(calibratedWhite: 0.26, alpha: 1).setFill()
        NSBezierPath(roundedRect: track, xRadius: 8, yRadius: 8).fill()
        guard duration > 0 else { return }

        let selection = CGRect(x: x(start), y: middle - 8, width: x(end) - x(start), height: 16)
        accent.withAlphaComponent(0.30).setFill()
        NSBezierPath(roundedRect: selection, xRadius: 6, yRadius: 6).fill()

        NSColor.white.setFill()
        let cursor = CGRect(x: x(position) - 1, y: middle - 12, width: 2, height: 24)
        NSBezierPath(roundedRect: cursor, xRadius: 1, yRadius: 1).fill()
        // Draw the handles over the playhead so both range endpoints stay visible.
        for center in [x(start), x(end)] {
            let handle = CGRect(x: center - 5, y: middle - 10, width: 10, height: 20)
            accent.setFill()
            NSBezierPath(roundedRect: handle, xRadius: 4, yRadius: 4).fill()
            NSColor(calibratedWhite: 0.18, alpha: 1).setFill()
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
