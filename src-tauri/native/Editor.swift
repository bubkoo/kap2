import AppKit
import AVKit

@MainActor
final class Editor: NSWindowController {
    private let player = AVPlayer()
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
        window.minSize = NSSize(width: 480, height: 420)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 1)
        window.isReleasedWhenClosed = false
        window.center()

        let preview = AVPlayerView()
        preview.player = player
        preview.controlsStyle = .none
        preview.videoGravity = .resizeAspect
        preview.wantsLayer = true
        preview.layer?.backgroundColor = NSColor.black.cgColor
        preview.layer?.cornerRadius = 20
        preview.layer?.masksToBounds = true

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
        let controls = NSStackView(views: [
            row("播放位置", playhead, position),
            row("起点", start, inTime),
            row("终点", end, outTime),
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
        source = url
        if exportTask == nil { exportStatus.stringValue = "" }
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        player.pause()
        player.replaceCurrentItem(with: item)
        duration = 0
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
                guard player.currentItem === item else { return }
                guard length.isFinite, length > 0 else {
                    outTime.stringValue = "视频时长无效"
                    return
                }
                duration = length
                for slider in [playhead, start, end] {
                    slider.maxValue = length
                    slider.isEnabled = true
                }
                end.doubleValue = length
                updateRange()
                refreshExportActions()
            } catch {
                if player.currentItem === item {
                    outTime.stringValue = "无法加载视频"
                }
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
                self.export(format, source: source, destination: destination, range: range)
            }
            self.refreshExportActions()
        }
    }

    private func export(_ format: VideoExport, source: URL, destination: URL, range: CMTimeRange) {
        exportStatus.stringValue = "正在导出 \(format.rawValue.uppercased())…"
        exportTask = Task {
            defer {
                exportTask = nil
                refreshExportActions()
            }
            do {
                try await format.write(source: source, destination: destination, range: range)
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
