import AppKit
import AVFoundation

@MainActor
final class Editor: NSWindowController {
    private let player = AVPlayer()
    private let preview = CropPreview(frame: .zero)
    private let cropStatus = NSTextField(labelWithString: "全画面")
    private var videoSize = CGSize.zero
    private var crop: CGRect?
    private let playhead = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let start = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let end = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let position = NSTextField(labelWithString: "0:00.00")
    private let inTime = NSTextField(labelWithString: "0:00.00")
    private let outTime = NSTextField(labelWithString: "0:00.00")
    private let exportMP4 = NSButton()
    private let exportGIF = NSButton()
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
        window.center()

        preview.playerLayer.player = player
        preview.onChange = { [weak self] crop in
            guard let self else { return }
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

        let playback = NSButton(title: "播放选区 / 暂停", target: self, action: #selector(togglePlayback))
        exportMP4.title = "导出 MP4"
        exportMP4.target = self
        exportMP4.action = #selector(saveMP4)
        exportGIF.title = "导出 GIF"
        exportGIF.target = self
        exportGIF.action = #selector(saveGIF)
        cancelExport.title = "取消导出"
        cancelExport.target = self
        cancelExport.action = #selector(cancel)
        let exportActions = NSStackView(views: [playback, exportMP4, exportGIF, cancelExport])
        exportActions.spacing = 8
        exportStatus.maximumNumberOfLines = 2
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
        let controls = NSStackView(views: [
            row("播放位置", playhead, position),
            row("起点", start, inTime),
            row("终点", end, outTime),
            cropControls,
            gifOptions,
            gifEstimate,
            exportActions,
            exportStatus
        ])
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 10
        controls.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        controls.wantsLayer = true
        controls.layer?.backgroundColor = NSColor(calibratedWhite: 0.15, alpha: 1).cgColor
        controls.layer?.cornerRadius = 18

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
        for item in controls.arrangedSubviews.prefix(3) {
            item.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -32).isActive = true
        }
        for slider in [playhead, start, end] {
            slider.target = self
            slider.isContinuous = true
            slider.isEnabled = false
        }
        playhead.action = #selector(seekFromSlider)
        start.action = #selector(adjustRange(_:))
        end.action = #selector(adjustRange(_:))
        refreshExportActions()
        playbackObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 15), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, let item = self.player.currentItem else { return }
                self.playhead.doubleValue = time.seconds
                self.position.stringValue = self.timestamp(time.seconds)
                if self.player.rate != 0, time >= item.forwardPlaybackEndTime {
                    self.player.pause()
                }
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosing),
                                               name: NSWindow.willCloseNotification, object: window)
    }

    required init?(coder: NSCoder) { nil }

    func showRecording(_ url: URL) {
        estimateTask?.cancel()
        gifEstimate.stringValue = "正在加载…"
        videoSize = .zero
        duration = 0
        preview.setVideoSize(.zero)
        source = url
        if exportTask == nil { exportStatus.stringValue = "" }
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        player.pause()
        player.replaceCurrentItem(with: item)
        refreshExportActions()
        for slider in [playhead, start, end] {
            slider.isEnabled = false
            slider.doubleValue = 0
        }
        position.stringValue = timestamp(0)
        inTime.stringValue = timestamp(0)
        outTime.stringValue = "正在加载…"
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)

        Task {
            do {
                let length = try await asset.load(.duration).seconds
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    outTime.stringValue = "无法加载视频画面"
                    return
                }
                let geometry = try await VideoGeometry.load(track)
                guard player.currentItem === item else { return }
                guard length.isFinite, length > 0 else {
                    outTime.stringValue = "视频时长无效"
                    return
                }
                videoSize = geometry.size
                preview.setVideoSize(videoSize)
                duration = length
                for slider in [playhead, start, end] {
                    slider.maxValue = length
                    slider.isEnabled = true
                }
                end.doubleValue = length
                updateRange()
                scheduleGIFEstimate()
                refreshExportActions()
            } catch {
                if player.currentItem === item {
                    outTime.stringValue = "无法加载视频"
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
        guard let source, duration > 0, window?.isVisible == true else { return }
        let range = CMTimeRange(start: time(start.doubleValue), end: time(end.doubleValue))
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

    @objc private func saveMP4() { save(.mp4) }

    @objc private func saveGIF() { save(.gif) }

    @objc private func cancel() {
        exportTask?.cancel()
        cancelExport.isEnabled = false
        exportStatus.stringValue = "正在取消…"
    }

    private func refreshExportActions() {
        let canExport = duration > 0 && exportTask == nil && !selectingDestination
        exportMP4.isEnabled = canExport
        exportGIF.isEnabled = canExport
        cancelExport.isHidden = exportTask == nil
        cancelExport.isEnabled = exportTask != nil
    }

    private func save(_ format: VideoExport) {
        guard let source, let window, duration > 0, exportTask == nil, !selectingDestination else { return }
        let range = CMTimeRange(start: time(start.doubleValue), end: time(end.doubleValue))
        let crop = crop
        let settings = gifSettings
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-剪辑." + format.rawValue
        selectingDestination = true
        refreshExportActions()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.selectingDestination = false
            if response == .OK, let destination = panel.url {
                self.export(format, source: source, destination: destination, range: range, settings: settings, crop: crop)
            }
            self.refreshExportActions()
        }
    }

    private func export(_ format: VideoExport, source: URL, destination: URL, range: CMTimeRange, settings: GIFSettings, crop: CGRect?) {
        exportStatus.stringValue = "正在导出 \(format.rawValue.uppercased())…"
        exportTask = Task {
            defer {
                exportTask = nil
                refreshExportActions()
            }
            do {
                try await format.write(source: source, destination: destination, range: range, gifSettings: settings, crop: crop)
                exportStatus.stringValue = "已导出 \(destination.lastPathComponent)"
            } catch {
                exportStatus.stringValue = Task.isCancelled ? "已取消导出" : "导出失败：\(error.localizedDescription)"
            }
        }
    }

    private func row(_ label: String, _ slider: NSSlider, _ value: NSTextField) -> NSStackView {
        let title = NSTextField(labelWithString: label)
        title.widthAnchor.constraint(equalToConstant: 65).isActive = true
        value.widthAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true
        value.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        value.alignment = .right
        slider.setAccessibilityLabel(label)
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        value.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [title, slider, value])
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    @objc private func windowClosing() {
        estimateTask?.cancel()
        player.pause()
    }

    @objc private func seekFromSlider() {
        player.pause()
        seek(to: playhead.doubleValue)
    }

    @objc private func adjustRange(_ slider: NSSlider) {
        let minimum = min(duration, 0.05)
        if slider === start {
            start.doubleValue = min(start.doubleValue, max(0, end.doubleValue - minimum))
        } else {
            end.doubleValue = max(end.doubleValue, min(duration, start.doubleValue + minimum))
        }
        player.pause()
        updateRange()
        scheduleGIFEstimate()
        seek(to: slider.doubleValue)
    }

    private func updateRange() {
        inTime.stringValue = timestamp(start.doubleValue)
        outTime.stringValue = timestamp(end.doubleValue)
        player.currentItem?.forwardPlaybackEndTime = time(end.doubleValue)
    }

    @objc private func togglePlayback() {
        guard duration > 0 else { return }
        if player.rate != 0 {
            player.pause()
            return
        }
        let current = player.currentTime().seconds
        if current < start.doubleValue || current >= end.doubleValue - 0.02 {
            player.seek(to: time(start.doubleValue), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.play()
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
