import AppKit
import AVFoundation

@MainActor
final class Editor: NSWindowController {
    var onImport: (([URL]) -> Void)?
    var onClose: (() -> Void)?
    private let library = RecordingLibrary.shared
    private var entryID: UUID?
    private var restoring = false
    private let player = AVPlayer()
    private let preview = VideoPreview(frame: .zero)
    private var videoSize = CGSize.zero
    private let timeline = EditorTimeline(frame: .zero)
    private let playback = Kap2ActionButton()
    private let mute = Kap2ActionButton()
    private let loopPlayback = Kap2ActionButton()
    private let undoTrim = Kap2ActionButton()
    private let redoTrim = Kap2ActionButton()
    private let trimLeft = Kap2ActionButton()
    private let trimRight = Kap2ActionButton()
    private var wantsPlayback = false
    private var reachedPlaybackEnd = false
    private var muteAudio = false
    private var hasAudio = false
    private let position = NSTextField(labelWithString: VideoTimecode.format(0))
    private let selection = NSTextField(labelWithString: "")
    private let hoverPreview = HoverPreviewStack()
    private let hoverImage = NSImageView()
    private let hoverTime = NSTextField(labelWithString: "")
    private var hoverGenerator: AVAssetImageGenerator?
    private var hoverTask: Task<Void, Never>?
    private var hoverLeading: NSLayoutConstraint?
    private let formatPicker = Kap2ActionPopUpButton()
    private let destinationPicker = Kap2ActionPopUpButton()
    private let editPluginButton = Kap2ActionButton()
    private let widthField = NSTextField()
    private let heightField = NSTextField()
    private let scalePicker = Kap2ActionPopUpButton()
    private let fpsField = NSTextField()
    private let loopExport = Kap2ActionButton(checkboxWithTitle: L10n.text("export.loop"), target: nil, action: nil)
    private var loopOverride: Bool?
    private let scales = [100, 75, 50, 33, 25, 20, 10]
    private var exportScale = 1.0
    private var exportFPS = 30
    private var sourceFPS = VideoTimecode.defaultFrameRate
    private let exportButton = Kap2ActionButton()
    private let saveAsButton = Kap2ActionButton()
    private weak var exportToolbar: EditorExportToolbar?
    private var scrubTask: Task<Void, Never>?
    private weak var editorInfo: NSStackView?
    private let editorNotice = NSTextField(wrappingLabelWithString: "")
    private let gifEstimate = NSTextField(labelWithString: L10n.text("common.loading"))
    private var estimateTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var activeHistoryExport: UUID?
    private enum Destination: Equatable {
        case disk, clipboard, application, plugin(String)

        var key: String {
            switch self {
            case .disk: "disk"
            case .clipboard: "clipboard"
            case .application: "application"
            case .plugin(let id): id
            }
        }
    }
    private var destinations: [Destination] = [.disk, .clipboard, .application]
    private var editPlugin: String?
    private struct ExportRequest {
        let source: URL
        let format: VideoExport
        let range: CMTimeRange
        let size: ExportSize
        let fps: Int
        let loops: Bool
        let lossyGIF: Bool
        let muteAudio: Bool
        let destination: Destination
        let editPlugin: String?
    }
    private var selectingDestination = false
    private var source: URL?
    private var sourceFingerprint: RecordingEntry.Fingerprint?
    private var duration = 0.0
    private var loadTask: Task<Void, Never>?
    private var readyActions: [(Editor) -> Void] = []
    private var playbackObserver: Any?
    private var playbackEndObserver: NSObjectProtocol?

    init() {
        let window = EditorWindow(
            contentRect: CGRect(origin: .zero, size: EditorWindow.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        window.configureChrome(title: L10n.text("editor.title"))
        window.backgroundColor = .windowBackgroundColor
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true

        preview.playerLayer.player = player

        playback.target = self
        playback.action = #selector(togglePlayback)
        mute.target = self
        mute.action = #selector(toggleMute)
        loopPlayback.setButtonType(.pushOnPushOff)
        updateControl(loopPlayback, symbol: "repeat", title: L10n.text("editor.loopPlayback"))
        loopPlayback.state = AppOptions.shared.loopPlayback ? .on : .off
        loopPlayback.target = self
        loopPlayback.action = #selector(playbackLoopChanged)
        window.onShortcut = { [weak self] event in self?.handleShortcut(event) == true }
        window.onModifiersChanged = { [weak timeline] modifiers in timeline?.refreshPointer(modifiers: modifiers) }
        updatePlaybackButton()
        updateMuteButton()
        let transportTimeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        position.font = transportTimeFont
        selection.font = transportTimeFont
        selection.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let zoomOut = Kap2ActionButton()
        zoomOut.target = self
        zoomOut.action = #selector(zoomTimelineOut)
        updateControl(zoomOut, symbol: "minus.magnifyingglass", title: L10n.text("editor.timeline.zoomOut"))
        let zoomIn = Kap2ActionButton()
        zoomIn.target = self
        zoomIn.action = #selector(zoomTimelineIn)
        updateControl(zoomIn, symbol: "plus.magnifyingglass", title: L10n.text("editor.timeline.zoomIn"))
        let fit = Kap2ActionButton(title: L10n.text("editor.timeline.fit"), target: self, action: #selector(fitTimeline))
        fit.setAccessibilityLabel(L10n.text("editor.timeline.fitHelp"))
        fit.toolTip = L10n.text("editor.timeline.fitHelp")
        for button in [zoomOut, zoomIn, fit] { button.controlSize = .small }
        timeline.onZoomChange = { [weak timeline] in
            zoomOut.isEnabled = timeline?.canZoomOut == true
            fit.isEnabled = zoomOut.isEnabled
            zoomIn.isEnabled = timeline?.canZoomIn == true
        }
        timeline.onZoomChange?()
        let zoomOptions = NSStackView(views: [zoomOut, fit, zoomIn])
        zoomOptions.spacing = 4
        zoomOptions.alignment = .centerY

        for button in [playback, mute, loopPlayback] { button.controlSize = .small }
        let transport = NSStackView(views: [playback, mute, loopPlayback])
        transport.spacing = 5
        transport.alignment = .centerY

        let playbackRow = NSStackView(views: [transport, position, makeTrimControls(), spacer, selection, zoomOptions])
        playbackRow.spacing = 10
        playbackRow.setCustomSpacing(13, after: transport)
        playbackRow.setCustomSpacing(13, after: selection)
        playbackRow.setVisibilityPriority(.detachOnlyIfNecessary, for: selection)
        playbackRow.edgeInsets = NSEdgeInsets(top: 0, left: TimelineProjection.inset,
                                              bottom: 0, right: TimelineProjection.inset)
        playbackRow.alignment = .centerY

        formatPicker.addItems(withTitles: VideoExport.allCases.map(\.title))
        formatPicker.setAccessibilityLabel(L10n.text("export.format"))
        formatPicker.target = self
        formatPicker.action = #selector(formatChanged)
        destinationPicker.setAccessibilityLabel(L10n.text("export.destination"))
        destinationPicker.target = self
        destinationPicker.action = #selector(destinationChanged)
        editPluginButton.target = self
        editPluginButton.action = #selector(showEditPlugins)
        updateControl(editPluginButton, symbol: "plus", title: L10n.text("plugins.edit.add"))
        exportButton.title = L10n.text("export.convert")
        exportButton.toolTip = DesktopShortcut.convert.tooltip(exportButton.title)
        exportButton.bezelStyle = .rounded
        exportButton.keyEquivalent = ""
        exportButton.target = self
        exportButton.action = #selector(saveSelectedFormat)
        saveAsButton.target = self
        saveAsButton.action = #selector(saveSelectedFormatAs)
        updateControl(saveAsButton, symbol: "square.and.arrow.down", title: L10n.text("common.saveAs"))
        saveAsButton.toolTip = DesktopShortcut.saveAs.tooltip(L10n.text("common.saveAs"))
        let exportRow = NSStackView(views: [editPluginButton, formatPicker, destinationPicker, exportButton, saveAsButton])
        exportRow.alignment = .centerY
        exportRow.spacing = 8
        for popup in [formatPicker, destinationPicker, scalePicker] { popup.controlSize = .small }
        editPluginButton.controlSize = .small
        exportButton.controlSize = .small
        saveAsButton.controlSize = .small
        destinationPicker.widthAnchor.constraint(lessThanOrEqualToConstant: 143).isActive = true
        editorNotice.maximumNumberOfLines = 2
        editorNotice.lineBreakMode = .byTruncatingMiddle
        editorNotice.textColor = .secondaryLabelColor

        for (field, label, width) in [
            (widthField, L10n.text("export.width"), 58.0), (heightField, L10n.text("export.height"), 58.0), (fpsField, L10n.text("export.frameRate"), 40.0)
        ] {
            field.setAccessibilityLabel(label)
            field.controlSize = .small
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            field.alignment = .center
            (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = true
            field.target = self
            field.action = #selector(exportNumberChanged(_:))
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        scalePicker.setAccessibilityLabel(L10n.text("export.scale"))
        scalePicker.target = self
        scalePicker.action = #selector(scaleChanged)
        loopExport.state = .on
        loopExport.controlSize = .small
        loopExport.target = self
        loopExport.action = #selector(loopChanged)
        let sizeOptions = NSStackView(views: [
            NSTextField(labelWithString: L10n.text("common.size")), widthField, NSTextField(labelWithString: "×"), heightField,
            scalePicker, NSTextField(labelWithString: "FPS"), fpsField, loopExport
        ])
        sizeOptions.alignment = .centerY
        sizeOptions.spacing = 7
        gifEstimate.textColor = .secondaryLabelColor
        gifEstimate.maximumNumberOfLines = 2
        let toolbar = EditorExportToolbar(sizeOptions: sizeOptions, exportActions: exportRow)
        exportToolbar = toolbar

        let controls = NSStackView(views: [playbackRow, timeline])
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.appearance = NSAppearance(named: .darkAqua)
        controls.spacing = 8
        let timelinePanelInset: CGFloat = 14
        controls.edgeInsets = NSEdgeInsets(top: 11, left: timelinePanelInset,
                                           bottom: 8, right: timelinePanelInset)
        controls.wantsLayer = true
        controls.layer?.backgroundColor = NSColor(calibratedWhite: 0.10, alpha: 1).cgColor
        controls.translatesAutoresizingMaskIntoConstraints = false

        let info = Kap2SurfaceStack(views: [gifEstimate, editorNotice])
        info.orientation = .vertical
        info.alignment = .leading
        info.spacing = 4
        info.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        info.appearance = NSAppearance(named: .darkAqua)
        info.style(cornerRadius: 10, floating: true)
        info.translatesAutoresizingMaskIntoConstraints = false
        editorInfo = info
        preview.addSubview(info)

        let content = NSStackView(views: [preview, controls, toolbar])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 0
        content.translatesAutoresizingMaskIntoConstraints = false
        let root = EditorRootView()
        root.onDrop = { [weak self] urls in self?.onImport?(urls) }
        root.addSubview(content)
        window.contentView = root
        window.installTitleBar(in: root)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            preview.widthAnchor.constraint(equalTo: content.widthAnchor),
            preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            toolbar.widthAnchor.constraint(equalTo: content.widthAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: EditorWindow.toolbarHeight)
        ])
        NSLayoutConstraint.activate([
            controls.widthAnchor.constraint(equalTo: content.widthAnchor),
            playbackRow.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -2 * timelinePanelInset),
            timeline.widthAnchor.constraint(equalTo: playbackRow.widthAnchor),
            timeline.heightAnchor.constraint(equalToConstant: EditorTimeline.preferredHeight),
            info.leadingAnchor.constraint(equalTo: preview.leadingAnchor, constant: 12),
            info.trailingAnchor.constraint(lessThanOrEqualTo: preview.trailingAnchor, constant: -12),
            info.bottomAnchor.constraint(equalTo: preview.bottomAnchor, constant: -8),
            gifEstimate.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            editorNotice.widthAnchor.constraint(lessThanOrEqualToConstant: 340)
        ])
        timeline.onEdit = { [weak self] rangeChanged, playheadMoved in
            self?.editTimeline(rangeChanged: rangeChanged, playheadMoved: playheadMoved)
        }
        timeline.onHover = { [weak self] seconds in self?.showHoverFrame(at: seconds) }
        timeline.onInteraction = { [weak self] interaction in
            guard let self else { return }
            scrubTask?.cancel()
            scrubTask = nil
            switch interaction {
            case .began:
                syncPlayback()
            case .seekCompleted:
                wantsPlayback = false
                syncPlayback(from: timeline.position)
            case let .ended(preservingPlayhead):
                syncPlayback(from: timeline.position, preservingPlayhead: preservingPlayhead)
            }
        }
        timeline.onRangeCommit = { [weak self] in
            self?.updateTrimControls()
            self?.scheduleGIFEstimate()
            self?.persistEdits()
        }
        setupHoverPreview()
        reloadDestinations()
        refreshExportActions()
        playbackObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 15), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.duration > 0 else { return }
                if self.player.rate != 0 && !self.timeline.isDragging && !self.reachedPlaybackEnd {
                    self.setPosition(time.seconds, follow: true)
                }
            }
        }
        playbackEndObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let ended = notification.object as? AVPlayerItem else { return }
            let endedID = ObjectIdentifier(ended)
            MainActor.assumeIsolated {
                guard let self, let item = self.player.currentItem,
                      ObjectIdentifier(item) == endedID else { return }
                self.playbackDidEnd()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosing),
                                               name: NSWindow.willCloseNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowLostFocus),
                                               name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowGainedFocus),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(libraryIssue),
                                               name: RecordingLibrary.issue, object: library)
        NotificationCenter.default.addObserver(self, selector: #selector(pluginsChanged),
                                               name: KapPlugins.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(optionsChanged),
                                               name: AppOptions.changed, object: nil)
        if let history = timeline.undoManager {
            // Undo and redo button availability is final after the history group closes.
            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(updateTrimControls),
                                                       name: name, object: history)
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    func showRecording(_ entry: RecordingEntry) {
        let url = URL(fileURLWithPath: entry.path)
        sourceFingerprint = entry.fingerprint
        restoring = true
        entryID = entry.id
        let saved = library.settings(entry.id)
        let filename = url.lastPathComponent
        if let window = window as? EditorWindow {
            window.placeOnActiveScreen()
            let isKapRecording = url.deletingLastPathComponent() == RecordingLibrary.recordingsDirectory
                && filename.hasPrefix("Kap2-")
            window.setEditorTitle(isKapRecording ? String(filename.dropFirst(5)) : filename)
        }
        estimateTask?.cancel()
        showHoverFrame(at: nil)
        hoverGenerator = nil
        loopPlayback.state = AppOptions.shared.loopPlayback ? .on : .off
        wantsPlayback = true
        reachedPlaybackEnd = false
        hasAudio = false
        gifEstimate.stringValue = L10n.text("common.loading")
        videoSize = .zero
        preview.sourceSize = .zero
        duration = 0
        sourceFPS = VideoTimecode.defaultFrameRate
        source = url
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        player.pause()
        player.replaceCurrentItem(with: item)
        refreshExportActions()
        timeline.load()
        setPosition(0)
        selection.stringValue = L10n.text("common.loading")
        updatePlaybackButton()
        updateMuteButton()
        present()

        loadTask = Task { [weak self] in
            guard let self else { return }
            defer { loadTask = nil; readyActions.removeAll() }
            do {
                let length = try await asset.load(.duration).seconds
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    if player.currentItem === item { selection.stringValue = L10n.text("editor.loadTrackError") }
                    return
                }
                let geometry = try await VideoGeometry.load(track)
                let nominalFPS = Double((try? await track.load(.nominalFrameRate)) ?? 0)
                let durationPerFrame = ((try? await track.load(.minFrameDuration)) ?? .invalid).seconds
                let hasAudio = (try? await asset.loadTracks(withMediaType: .audio).isEmpty) == false
                guard !Task.isCancelled, player.currentItem === item else { return }
                guard length.isFinite, length > 0 else {
                    selection.stringValue = L10n.text("editor.invalidDuration")
                    return
                }
                videoSize = geometry.size
                preview.sourceSize = geometry.size
                self.hasAudio = hasAudio
                muteAudio = saved.muteAudio ?? false
                duration = length
                sourceFPS = entry.frameRate ?? VideoTimecode.nominalRate(nominalFPS)
                let frameDuration = TimelineSelection.sourceFrameDuration(estimatedRate: nominalFPS,
                    savedRate: entry.frameRate, minimumDuration: durationPerFrame)
                timeline.load(asset: asset, duration: length, frameDuration: frameDuration,
                              frameRate: sourceFPS, start: saved.start, end: saved.end)
                let format = VideoExport(rawValue: saved.format) ?? .mp4
                formatPicker.selectItem(at: VideoExport.allCases.firstIndex(of: format) ?? 0)
                exportFPS = boundedFPS(saved.exportFPS ?? (format == .gif ? saved.gifFPS : sourceFPS))
                let longestSide = max(videoSize.width, videoSize.height)
                exportScale = boundedScale(saved.exportScale ?? (format == .gif ? min(1, Double(saved.gifSide) / longestSide) : 1))
                editPlugin = saved.editPlugin
                loopOverride = saved.exportLoops
                loopExport.state = (loopOverride ?? AppOptions.shared.loopExports) ? .on : .off
                updateEditPluginButton()
                reloadDestinations(preferred: saved.exportDestination)
                refreshExportSize()
                restoring = false
                library.updateMetadata(entry.id, duration: length, size: videoSize, frameRate: sourceFPS)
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
                updateMuteButton()
                syncPlayback()
                scheduleGIFEstimate()
                refreshExportActions()
                readyActions.forEach { $0(self) }
            } catch {
                if player.currentItem === item {
                    selection.stringValue = L10n.text("editor.loadError")
                }
            }
        }
    }

    func present() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func uses(_ entry: RecordingEntry) -> Bool {
        source?.path == entry.path && sourceFingerprint == entry.fingerprint
    }

    func closeForChangedSource(_ entry: RecordingEntry) {
        if sourceFingerprint != entry.fingerprint { restoring = true }
        close()
    }

    func whenReady(_ action: @escaping (Editor) -> Void) {
        if duration > 0 { action(self) }
        else if loadTask != nil { readyActions.append(action) }
    }

    @objc private func libraryIssue() { refreshExportActions() }

    private func persistEdits() {
        guard !restoring, duration > 0, let entryID else { return }
        // Retain a legacy crop for older versions that can display and edit it.
        let savedCrop = library.settings(entryID).crop
        library.updateSettings(entryID, EditSettings(start: timeline.start, end: timeline.end, crop: savedCrop,
            format: selectedFormat.rawValue, gifSide: gifSettings.longestSide, gifFPS: exportFPS,
            muteAudio: muteAudio ? true : nil, exportScale: exportScale, exportFPS: exportFPS,
            exportDestination: selectedDestination.key, editPlugin: editPlugin, exportLoops: loopOverride))
    }

    private var outputSize: ExportSize {
        func dimension(_ value: CGFloat) -> Int {
            let pixels = max(2, Int((value * exportScale).rounded()))
            return selectedFormat.isAnimatedImage ? pixels : max(2, pixels - pixels % 2)
        }
        return ExportSize(width: dimension(videoSize.width), height: dimension(videoSize.height))
    }

    private func boundedScale(_ scale: Double) -> Double {
        let shortest = max(min(videoSize.width, videoSize.height), 1)
        return scale.isFinite ? min(1, max(2 / shortest, scale)) : 1
    }

    private func boundedFPS(_ value: Int) -> Int {
        let limit = min(240, sourceFPS)
        return min(limit, max(min(5, limit), value))
    }

    private func refreshExportSize() {
        let size = outputSize
        widthField.stringValue = duration > 0 ? String(size.width) : ""
        heightField.stringValue = duration > 0 ? String(size.height) : ""
        fpsField.stringValue = duration > 0 ? String(exportFPS) : ""
        let selectedPercent = exportScale * 100
        scalePicker.removeAllItems()
        scalePicker.addItems(withTitles: scales.map { "\($0)%" })
        if let index = scales.firstIndex(where: { abs(Double($0) - selectedPercent) < 0.001 }) {
            scalePicker.selectItem(at: index)
        } else {
            scalePicker.addItem(withTitle: selectedPercent.formatted(.number.precision(.fractionLength(0...1))) + "%")
            scalePicker.lastItem?.isEnabled = false
            scalePicker.selectItem(at: scales.count)
        }
    }

    private var gifSettings: GIFSettings {
        GIFSettings(longestSide: max(outputSize.width, outputSize.height), fps: exportFPS,
                    outputSize: outputSize, loops: loopExport.state == .on, lossy: AppOptions.shared.lossyGIF)
    }

    @objc private func exportNumberChanged(_ field: NSTextField) {
        guard duration > 0 else { return }
        if let value = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) {
            if field === fpsField {
                exportFPS = boundedFPS(value)
            } else {
                let sourceSize = field === widthField ? videoSize.width : videoSize.height
                exportScale = boundedScale(Double(value) / max(1, sourceSize))
            }
        }
        refreshExportSize()
        scheduleGIFEstimate()
        persistEdits()
    }

    @objc private func scaleChanged() {
        guard scales.indices.contains(scalePicker.indexOfSelectedItem) else { return }
        exportScale = boundedScale(Double(scales[scalePicker.indexOfSelectedItem]) / 100)
        refreshExportSize()
        scheduleGIFEstimate()
        persistEdits()
    }

    private func scheduleGIFEstimate() {
        let previous = estimateTask
        previous?.cancel()
        guard !restoring, selectedFormat == .gif, let source, duration > 0, window?.isVisible == true else { return }
        guard editPlugin == nil else {
            gifEstimate.stringValue = L10n.text("export.gifEstimateWithEditPlugin")
            return
        }
        let range = CMTimeRange(start: time(timeline.start), end: time(timeline.end))
        let settings = gifSettings
        gifEstimate.stringValue = L10n.text("export.gifEstimating")
        let debounceUntil = ContinuousClock.now.advanced(by: .milliseconds(240))
        estimateTask = Task { [weak self] in
            await previous?.value
            do {
                try Task.checkCancellation()
                try await Task.sleep(until: debounceUntil, clock: .continuous)
                try Task.checkCancellation()
                let bytes = try await VideoExport.estimateGIF(source: source, range: range, settings: settings)
                try Task.checkCancellation()
                let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                self?.gifEstimate.stringValue = L10n.text("export.gifEstimate", ["size": formatted])
            } catch {
                guard !Task.isCancelled else { return }
                self?.gifEstimate.stringValue = L10n.text("export.gifEstimateUnavailable")
            }
        }
    }

    private var selectedFormat: VideoExport {
        VideoExport.allCases.indices.contains(formatPicker.indexOfSelectedItem)
            ? VideoExport.allCases[formatPicker.indexOfSelectedItem] : .mp4
    }

    private var selectedDestination: Destination {
        destinations.indices.contains(destinationPicker.indexOfSelectedItem)
            ? destinations[destinationPicker.indexOfSelectedItem] : .disk
    }

    private func reloadDestinations(preferred: String? = nil) {
        let key = preferred ?? selectedDestination.key
        let services = KapPlugins.shared.services(.share).filter { $0.formats.contains(selectedFormat) }
        destinations = [.disk, .clipboard, .application] + services.map { .plugin($0.id) }
        destinationPicker.removeAllItems()
        for title in [L10n.text("export.disk"), L10n.text("export.clipboard"), L10n.text("export.openWith")] + services.map(\.title) {
            destinationPicker.menu?.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
        destinationPicker.selectItem(at: destinations.firstIndex { $0.key == key } ?? 0)
    }

    @objc private func destinationChanged() {
        refreshExportActions()
        persistEdits()
    }
    @objc private func loopChanged() {
        loopOverride = loopExport.state == .on
        scheduleGIFEstimate()
        persistEdits()
    }

    @objc private func optionsChanged() {
        let options = AppOptions.shared
        if loopOverride == nil { loopExport.state = options.loopExports ? .on : .off }
        scheduleGIFEstimate()
    }

    @objc private func pluginsChanged() {
        reloadDestinations()
        let previous = editPlugin
        updateEditPluginButton()
        if editPlugin != previous { scheduleGIFEstimate() }
        persistEdits()
    }

    private func updateEditPluginButton() {
        let service = KapPlugins.shared.service(editPlugin, kind: .edit)
        editPlugin = service?.id
        updateControl(editPluginButton, symbol: service == nil ? "plus" : "wand.and.stars",
                      title: service.map { L10n.text("plugins.edit.selected", ["name": $0.title]) } ?? L10n.text("plugins.edit.add"))
    }

    @objc private func showEditPlugins() {
        let menu = NSMenu()
        let none = NSMenuItem(title: L10n.text("plugins.edit.none"), action: #selector(pickEditPlugin(_:)), keyEquivalent: "")
        none.target = self
        none.state = editPlugin == nil ? .on : .off
        menu.addItem(none)
        for service in KapPlugins.shared.services(.edit) {
            let item = NSMenuItem(title: service.title, action: #selector(pickEditPlugin(_:)), keyEquivalent: "")
            item.representedObject = service.id
            item.target = self
            item.state = editPlugin == service.id ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let manage = NSMenuItem(title: L10n.text("plugins.manage"), action: #selector(managePlugins), keyEquivalent: "")
        manage.target = self
        menu.addItem(manage)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: editPluginButton.bounds.minY), in: editPluginButton)
    }

    @objc private func pickEditPlugin(_ item: NSMenuItem) {
        editPlugin = item.representedObject as? String
        updateEditPluginButton()
        scheduleGIFEstimate()
        persistEdits()
    }

    @objc private func managePlugins() { KapPluginPreferences.shared.present() }

    @objc private func formatChanged() {
        reloadDestinations()
        refreshExportSize()
        refreshExportActions()
        updateMuteButton()
        scheduleGIFEstimate()
        persistEdits()
    }

    @objc private func saveSelectedFormat() { submitExport(saveAs: false) }
    @objc private func saveSelectedFormatAs() { submitExport(saveAs: true) }

    private func submitExport(saveAs: Bool) {
        guard let source, duration > 0 else { return }
        window?.makeFirstResponder(nil)
        chooseDestination(ExportRequest(source: source, format: selectedFormat,
            range: CMTimeRange(start: time(timeline.start), end: time(timeline.end)),
            size: outputSize, fps: exportFPS, loops: loopExport.state == .on, lossyGIF: AppOptions.shared.lossyGIF,
            muteAudio: muteAudio,
            destination: selectedDestination, editPlugin: editPlugin), saveAs: saveAs)
    }

    private func refreshExportActions() {
        let canExport = duration > 0 && exportTask == nil && !selectingDestination
        for control in [formatPicker, destinationPicker, editPluginButton, widthField, heightField, scalePicker, fpsField, loopExport] {
            control.isEnabled = duration > 0
        }
        exportButton.isEnabled = canExport
        saveAsButton.isHidden = selectedDestination != .disk
        saveAsButton.isEnabled = canExport && !saveAsButton.isHidden
        loopExport.isHidden = !selectedFormat.isAnimatedImage
        gifEstimate.isHidden = selectedFormat != .gif
        editorNotice.stringValue = library.lastError ?? (exportTask != nil ? L10n.text("export.finishingPrevious") : "")
        editorNotice.isHidden = editorNotice.stringValue.isEmpty
        editorInfo?.isHidden = gifEstimate.isHidden && editorNotice.isHidden
    }

    private func chooseDestination(_ request: ExportRequest, saveAs: Bool = false) {
        guard let window, let item = player.currentItem, exportTask == nil, !selectingDestination else { return }
        showHoverFrame(at: nil)
        let filename = request.source.deletingPathExtension().lastPathComponent + "-edited." + request.format.fileExtension
        let cacheDirectory = URL.cachesDirectory.appending(path: "Kap2/Exports/\(UUID().uuidString)", directoryHint: .isDirectory)
        let cachedFile = cacheDirectory.appending(path: filename)
        if request.destination == .application {
            let panel = NSOpenPanel()
            panel.title = L10n.text("export.openWithTitle")
            panel.prompt = L10n.text("common.choosePlain")
            panel.directoryURL = URL(filePath: "/Applications")
            panel.allowedContentTypes = [.applicationBundle]
            panel.allowsMultipleSelection = false
            selectingDestination = true
            syncPlayback()
            refreshExportActions()
            panel.beginSheetModal(for: window) { [weak self] response in
                guard let self else { return }
                self.selectingDestination = false
                if response == .OK, self.player.currentItem === item, let application = panel.url {
                    self.export(request, to: cachedFile, application: application)
                }
                self.syncPlayback()
                self.refreshExportActions()
            }
            return
        }
        guard request.destination == .disk else {
            export(request, to: cachedFile)
            return
        }
        let files = FileManager.default
        let options = AppOptions.shared
        let preferred = options.exportFolder
        if preferred == RecordingLibrary.recordingsDirectory {
            try? files.createDirectory(at: preferred, withIntermediateDirectories: true)
        }
        func isWritableFolder(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && files.isWritableFile(atPath: url.path)
        }
        if !saveAs, isWritableFolder(preferred) {
            export(request, to: preferred.appendingPathComponent(filename), collisions: .number)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [request.format.contentType]
        panel.canCreateDirectories = true
        panel.directoryURL = [options.lastSaveAsFolder, preferred].compactMap { $0 }.first(where: isWritableFolder)
        panel.nameFieldStringValue = filename
        selectingDestination = true
        syncPlayback()
        refreshExportActions()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.selectingDestination = false
            if response == .OK, self.player.currentItem === item, let destination = panel.url {
                options.lastSaveAsFolder = destination.deletingLastPathComponent()
                self.export(request, to: destination)
            }
            self.syncPlayback()
            self.refreshExportActions()
        }
    }

    static func completeExport(writing write: () async throws -> Void,
                               delivering deliver: (() async throws -> L10n.Message?)?) async throws -> L10n.Message? {
        try await write()
        // For Save to Disk, a successful write is the final publication.
        guard let deliver else { return nil }
        try Task.checkCancellation()
        let status = try await deliver()
        try Task.checkCancellation()
        return status
    }

    private func export(_ request: ExportRequest, to destination: URL, application: URL? = nil,
                        collisions: VideoExport.CollisionPolicy = .replace) {
        exportToolbar?.closeOptions()
        showHoverFrame(at: nil)
        let historyID = UUID()
        let history = ExportHistory.shared
        activeHistoryExport = historyID
        let result = ExportResultWindow(id: historyID, filename: destination.lastPathComponent,
                                        format: request.format, size: request.size.size, sourceWindow: window)
        let cancel: () -> Void = { [weak self] in
            if self?.activeHistoryExport == historyID { self?.exportTask?.cancel() }
        }
        let retry: () -> Void = {
            Recorder.shared.openOriginal(request.source) { $0.chooseDestination(request, saveAs: collisions == .number) }
        }
        let back: () -> Void = { [weak self] in
            if let self, let window, window.isVisible || window.isMiniaturized { present() }
            else { Recorder.shared.openOriginal(request.source) }
        }
        result.present(back: back, cancel: cancel, retry: retry)
        history.begin(historyID, source: request.source, output: destination, format: request.format, cancel: cancel, retry: retry)
        let progress: KapPluginHost.Progress = { [weak self] message, fraction in
            guard let self, activeHistoryExport == historyID, exportTask?.isCancelled == false else { return }
            let fraction = fraction.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
            let detail = fraction.map { message + " · " + $0.formatted(.percent.precision(.fractionLength(0))) } ?? message
            result.updateProgress(detail, fraction: fraction)
            history.progress(historyID, detail: detail)
        }
        let exporting = L10n.text("export.result.exporting", ["format": request.format.title])
        let encodingProgress: VideoExport.ProgressHandler = { update in
            switch update {
            case .encoding(let fraction): progress(exporting, min(fraction, 0.99))
            case .finishing: progress(L10n.text("export.result.saving"), nil)
            }
        }
        exportTask = Task {
            defer {
                exportTask = nil
                activeHistoryExport = nil
                refreshExportActions()
            }
            let folder = destination.deletingLastPathComponent()
            let workspace = folder.appending(path: ".Kap2-edit-\(UUID().uuidString)", directoryHint: .isDirectory)
            var completed = false
            defer {
                try? FileManager.default.removeItem(at: workspace)
                if !completed, request.destination != .disk { try? FileManager.default.removeItem(at: folder) }
            }
            do {
                if collisions != .number { try VideoExport.validateDestination(destination, for: request.source) }
                if request.destination != .disk {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                }
                var source = request.source
                var range = request.range
                if let service = KapPlugins.shared.service(request.editPlugin, kind: .edit) {
                    progress(L10n.text("export.result.preparing"), nil)
                    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false,
                                                            attributes: [.posixPermissions: 0o700])
                    let input = workspace.appending(path: "input.mp4")
                    let edited = workspace.appending(path: "edited.mp4")
                    try await VideoExport.mp4.write(source: source, destination: input, range: range,
                                                      muteAudio: request.muteAudio, size: request.size, fps: request.fps)
                    progress(service.title, nil)
                    try await KapPlugins.shared.edit(service, input: input, output: edited, format: request.format,
                        size: request.size, fps: request.fps, duration: range.duration.seconds,
                        muteAudio: request.muteAudio, loops: request.loops, progress: progress)
                    source = edited
                    let asset = AVURLAsset(url: edited)
                    let length = try await asset.load(.duration)
                    guard length.seconds.isFinite, length.seconds > 0 else {
                        throw KapPluginError(L10n.text("plugins.edit.invalidOutput", ["name": service.title]))
                    }
                    range = CMTimeRange(start: .zero, duration: length)
                } else if request.editPlugin != nil {
                    throw KapPluginError(L10n.text("plugins.edit.unavailable"))
                }
                let deliver = { () async throws -> L10n.Message? in
                    progress(L10n.text("export.result.delivering"), nil)
                    switch request.destination {
                    case .disk: return nil
                    case .clipboard:
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        guard pasteboard.writeObjects([destination as NSURL]) else {
                            throw KapPluginError(L10n.text("export.copyFailed"))
                        }
                        return .init("export.copiedToClipboard")
                    case .application:
                        guard let application else { return nil }
                        let configuration = NSWorkspace.OpenConfiguration()
                        _ = try await NSWorkspace.shared.open([destination], withApplicationAt: application,
                                                               configuration: configuration)
                        return .init("export.openedIn", ["name": application.deletingPathExtension().lastPathComponent])
                    case .plugin(let id):
                        guard let service = KapPlugins.shared.service(id, kind: .share) else {
                            throw KapPluginError(L10n.text("plugins.share.unavailable"))
                        }
                        let exportSource = source
                        let exportRange = range
                        var alternatives: [VideoExport: Task<URL, Error>] = [:]
                        defer { alternatives.values.forEach { $0.cancel() } }
                        try await KapPlugins.shared.share(service, file: destination, format: request.format,
                            progress: progress) { alternate in
                            if alternate == request.format { return destination }
                            if let converted = alternatives[alternate] { return try await converted.value }
                            let target = folder.appending(path: alternate.rawValue, directoryHint: .isDirectory)
                            let converted = Task {
                                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                                let alternateFile = target.appending(path: destination.deletingPathExtension().lastPathComponent)
                                    .appendingPathExtension(alternate.fileExtension)
                                try await alternate.write(source: exportSource, destination: alternateFile, range: exportRange,
                                    gifSettings: GIFSettings(lossy: request.lossyGIF),
                                    muteAudio: request.muteAudio, size: request.size, fps: request.fps, loops: request.loops)
                                return alternateFile
                            }
                            alternatives[alternate] = converted
                            return try await converted.value
                        }
                        return .init("export.pluginCompleted", ["name": service.title])
                    }
                }
                progress(exporting, nil)
                var published = destination
                let status = try await Self.completeExport(writing: {
                    published = try await request.format.write(source: source, destination: destination, range: range,
                            gifSettings: GIFSettings(lossy: request.lossyGIF), muteAudio: request.muteAudio,
                            size: request.size, fps: request.fps, loops: request.loops, collisions: collisions, progress: encodingProgress)
                }, delivering: request.destination == .disk ? nil : deliver)
                completed = true
                history.finish(historyID, status: .completed, localizedDetail: status, output: published)
                result.show(published, format: request.format, status: status?.localized)
            } catch {
                let canceled = Task.isCancelled || error is CancellationError
                history.finish(historyID, status: canceled ? .canceled : .failed,
                               localizedDetail: canceled ? nil : .init("common.verbatim", error: error))
                result.fail(canceled ? L10n.text("export.canceled") : L10n.text("export.failed", ["detail": L10n.describe(error)]))
            }
        }
        refreshExportActions()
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
        let leading = hoverPreview.leadingAnchor.constraint(equalTo: preview.leadingAnchor, constant: 12)
        hoverLeading = leading
        NSLayoutConstraint.activate([
            leading,
            hoverPreview.bottomAnchor.constraint(equalTo: preview.bottomAnchor, constant: -8),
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
        let center = preview.convert(NSPoint(x: timeline.location(of: seconds), y: 0), from: timeline).x
        hoverLeading?.constant = min(max(12, center - 86), max(12, preview.bounds.width - 184))
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(45))
        hoverTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
                let target = min(seconds, max(0, duration - 1.0 / 60_000))
                // Keep generation requests and cancellation on the main actor.
                let frame: CGImage? = await withCheckedContinuation { continuation in
                    generator.generateCGImageAsynchronously(for: time(target)) { image, _, _ in
                        continuation.resume(returning: image)
                    }
                }
                try Task.checkCancellation()
                guard let frame else {
                    hoverPreview.isHidden = true
                    return
                }
                hoverImage.image = NSImage(cgImage: frame, size: .zero)
                hoverTime.stringValue = timestamp(seconds)
                hoverPreview.isHidden = false
            } catch {
                if !Task.isCancelled { hoverPreview.isHidden = true }
            }
        }
    }

    @objc private func windowLostFocus() {
        _ = timeline.cancelDrag()
        (window as? EditorWindow)?.updatePreviewHover(at: nil)
        showHoverFrame(at: nil)
        player.pause()
        updatePlaybackButton()
    }

    @objc private func windowGainedFocus() {
        if let window = window as? EditorWindow { window.updatePreviewHover(at: window.mouseLocationOutsideOfEventStream) }
        syncPlayback()
    }

    @objc private func windowClosing() {
        kap2RestoreMenuBarModeIfIdle()
        _ = timeline.cancelDrag()
        scrubTask?.cancel()
        scrubTask = nil
        exportToolbar?.closeOptions()
        persistEdits()
        do { try library.flush() } catch { library.report(error) }
        estimateTask?.cancel()
        loadTask?.cancel()
        timeline.releaseFrames()
        showHoverFrame(at: nil)
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let playbackObserver { player.removeTimeObserver(playbackObserver) }
        if let playbackEndObserver { NotificationCenter.default.removeObserver(playbackEndObserver) }
        playbackObserver = nil
        playbackEndObserver = nil
        onClose?()
    }

    private func setPosition(_ seconds: Double, follow: Bool = false) {
        guard seconds.isFinite else { return }
        timeline.updatePlayback(to: seconds, follow: follow)
        position.stringValue = timestamp(timeline.position)
    }

    private func editTimeline(rangeChanged: Bool, playheadMoved: Bool) {
        if rangeChanged {
            updateRange()
            reachedPlaybackEnd = false
        }
        if playheadMoved { position.stringValue = timestamp(timeline.position) }
        if !timeline.isDragging {
            syncPlayback(from: timeline.position, preservingPlayhead: !playheadMoved)
            return
        }
        guard playheadMoved, scrubTask == nil else { return }
        scrubTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(24))
            guard let self, !Task.isCancelled else { return }
            scrubTask = nil
            seek(to: playablePreviewTime(timeline.position))
        }
    }

    private func playablePreviewTime(_ position: Double) -> Double {
        if position == timeline.end {
            return max(timeline.start, position - 1.0 / 60_000)
        }
        return min(position, max(0, duration - 1.0 / 60_000))
    }

    private func updateRange() {
        selection.stringValue = "\(timestamp(timeline.start)) – \(timestamp(timeline.end))"
    }

    @objc private func zoomTimelineIn() { timeline.zoomIn() }
    @objc private func zoomTimelineOut() { timeline.zoomOut() }
    @objc private func fitTimeline() { timeline.fit() }

    private static let trimLeftSVG = """
        <svg aria-hidden="true" width="16" height="16" viewBox="0 0 24 24" fill="currentColor">
          <rect x="4" y="4.4" width="2.2" height="2.2"></rect>
          <rect x="8" y="4.4" width="2.2" height="2.2"></rect>
          <rect x="8" y="8.8" width="2.2" height="2.2"></rect>
          <rect x="8" y="13" width="2.2" height="2.2"></rect>
          <rect x="4" y="17.4" width="2.2" height="2.2"></rect>
          <rect x="8" y="17.4" width="2.2" height="2.2"></rect>
          <rect x="14" y="4.5" width="6" height="2"></rect>
          <rect x="14" y="4.5" width="2" height="15"></rect>
          <rect x="14" y="17.5" width="6" height="2"></rect>
        </svg>
        """

    private static let trimRightSVG = """
        <svg aria-hidden="true" width="16" height="16" viewBox="0 0 24 24" fill="currentColor">
          <rect x="4" y="4.5" width="6" height="2"></rect>
          <rect x="8" y="4.5" width="2" height="15"></rect>
          <rect x="4" y="17.5" width="6" height="2"></rect>
          <rect x="13.8" y="4.4" width="2.2" height="2.2"></rect>
          <rect x="17.8" y="4.4" width="2.2" height="2.2"></rect>
          <rect x="13.8" y="8.8" width="2.2" height="2.2"></rect>
          <rect x="13.8" y="13" width="2.2" height="2.2"></rect>
          <rect x="13.8" y="17.4" width="2.2" height="2.2"></rect>
          <rect x="17.8" y="17.4" width="2.2" height="2.2"></rect>
        </svg>
        """

    private static func trimImage(from svg: String) -> NSImage? {
        let image = NSImage(data: Data(svg.utf8))
        image?.isTemplate = true
        return image
    }

    private func makeTrimControls() -> NSStackView {
        let items: [(Kap2ActionButton, AnyObject, Selector, NSImage?, String)] = [
            (undoTrim, timeline, #selector(EditorTimeline.undoTrim),
             NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil), "menu.undo"),
            (redoTrim, timeline, #selector(EditorTimeline.redoTrim),
             NSImage(systemSymbolName: "arrow.uturn.forward", accessibilityDescription: nil), "menu.redo"),
            (trimLeft, self, #selector(trimTimelineLeft), Self.trimImage(from: Self.trimLeftSVG), "editor.timeline.trimLeft"),
            (trimRight, self, #selector(trimTimelineRight), Self.trimImage(from: Self.trimRightSVG), "editor.timeline.trimRight")
        ]
        for (button, target, action, image, label) in items {
            button.controlSize = .small
            button.target = target
            button.action = action
            updateControl(button, image: image, title: L10n.text(label))
        }
        for (button, shortcut) in [(undoTrim, DesktopShortcut.undo), (redoTrim, .redo),
                                   (trimLeft, .trimLeft), (trimRight, .trimRight)] {
            if let title = button.toolTip { button.toolTip = shortcut.tooltip(title) }
        }
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 12)
        ])
        let controls = NSStackView(views: [undoTrim, redoTrim, divider, trimLeft, trimRight])
        controls.spacing = 5
        controls.alignment = .centerY
        return controls
    }

    @objc private func updateTrimControls() {
        undoTrim.isEnabled = timeline.canUndoTrim
        redoTrim.isEnabled = timeline.canRedoTrim
        trimLeft.isEnabled = player.rate == 0 && timeline.canTrimAtPlayhead(.start)
        trimRight.isEnabled = player.rate == 0 && timeline.canTrimAtPlayhead(.end)
    }

    @objc private func trimTimelineLeft() {
        if player.rate == 0 { timeline.trimAtPlayhead(.start) }
    }

    @objc private func trimTimelineRight() {
        if player.rate == 0 { timeline.trimAtPlayhead(.end) }
    }

    private func updatePlaybackButton() {
        let title = player.rate != 0 ? L10n.text("editor.pause") : L10n.text("editor.playSelection")
        updateControl(playback, symbol: player.rate != 0 ? "pause.fill" : "play.fill", title: title)
        playback.toolTip = DesktopShortcut.space.tooltip(title)
        playback.isEnabled = duration > 0
        updateTrimControls()
    }

    @objc private func togglePlayback() {
        guard duration > 0 else { return }
        wantsPlayback.toggle()
        syncPlayback()
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        if DesktopShortcut.escape.matches(event) { return !event.isARepeat && timeline.cancelDrag() }
        let button: NSButton?
        switch event {
        case let key where DesktopShortcut.space.matches(key):
            let focusedControl = window?.firstResponder as? NSControl
            button = focusedControl == nil || focusedControl === playback ? playback : nil
        case let key where DesktopShortcut.trimLeft.matches(key): button = trimLeft
        case let key where DesktopShortcut.trimRight.matches(key): button = trimRight
        case let key where DesktopShortcut.convert.matches(key): button = exportButton
        case let key where DesktopShortcut.saveAs.matches(key): button = saveAsButton
        default: button = nil
        }
        guard let button, button.isEnabled else { return false }
        if !event.isARepeat { button.performClick(nil) }
        return true
    }

    @objc private func playbackLoopChanged() {
        let options = AppOptions.shared
        options.setLoopPlayback(loopPlayback.state == .on)
        loopPlayback.state = options.loopPlayback ? .on : .off
    }

    private func playbackDidEnd() {
        guard duration > 0, !timeline.isDragging else { return }
        reachedPlaybackEnd = true
        if !AppOptions.shared.loopPlayback {
            wantsPlayback = false
            setPosition(timeline.end)
        }
        syncPlayback()
    }

    private func syncPlayback(from requestedPosition: Double? = nil, preservingPlayhead: Bool = false) {
        if let requestedPosition, requestedPosition < timeline.start || requestedPosition >= timeline.end {
            wantsPlayback = false
        }
        if wantsPlayback, duration > 0, window?.isKeyWindow == true, !timeline.isDragging, !selectingDestination {
            player.currentItem?.forwardPlaybackEndTime = time(timeline.end)
            if !preservingPlayhead {
                let current = requestedPosition ?? player.currentTime().seconds
                if reachedPlaybackEnd || !current.isFinite || current < timeline.start || current >= timeline.end {
                    seek(to: timeline.start)
                    setPosition(timeline.start)
                } else if let requestedPosition {
                    seek(to: requestedPosition)
                }
            }
            player.play()
        } else {
            player.pause()
            player.currentItem?.forwardPlaybackEndTime = .invalid
            if !preservingPlayhead, let requestedPosition { seek(to: playablePreviewTime(requestedPosition)) }
        }
        updatePlaybackButton()
    }

    @objc private func toggleMute() {
        muteAudio.toggle()
        updateMuteButton()
        persistEdits()
    }

    private func updateMuteButton() {
        player.isMuted = muteAudio || selectedFormat.isAnimatedImage
        let quiet = !hasAudio || player.isMuted
        let title = selectedFormat.isAnimatedImage ? L10n.text("editor.formatNoAudio", ["format": selectedFormat.title])
            : !hasAudio ? L10n.text("editor.noAudio") : quiet ? L10n.text("editor.unmute") : L10n.text("editor.mute")
        updateControl(mute, symbol: quiet ? "speaker.slash" : "speaker.wave.2", title: title)
        mute.isEnabled = hasAudio && !selectedFormat.isAnimatedImage
    }

    private func updateControl(_ button: NSButton, symbol: String, title: String) {
        updateControl(button, image: NSImage(systemSymbolName: symbol, accessibilityDescription: title), title: title)
    }

    private func updateControl(_ button: NSButton, image: NSImage?, title: String) {
        button.image = image
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(title)
        button.toolTip = title
    }

    private func seek(to seconds: Double) {
        reachedPlaybackEnd = false
        player.seek(to: time(seconds), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 60_000)
    }

    private func timestamp(_ seconds: Double) -> String {
        VideoTimecode.format(seconds, frameRate: sourceFPS)
    }
}

@MainActor
private final class EditorWindow: ShortcutWindow {
    static let defaultSize = NSSize(width: 1040, height: 760)
    private static let minimumSize = NSSize(width: 540, height: 520)
    static let toolbarHeight: CGFloat = 48
    var onModifiersChanged: ((NSEvent.ModifierFlags) -> Void)?
    private(set) var pointerOverPreview = false
    private let hoverTitleBar = EditorTitleBar(frame: .zero)
    private var titleBarHeight: NSLayoutConstraint?

    func configureChrome(title: String) {
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        titlebarSeparatorStyle = .none
        setEditorTitle(title)
        updateWindowControls()
    }

    func setEditorTitle(_ title: String) {
        self.title = title
        hoverTitleBar.label.stringValue = title
    }

    func installTitleBar(in root: NSView) {
        hoverTitleBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(hoverTitleBar)
        let height = hoverTitleBar.heightAnchor.constraint(equalToConstant: 32)
        titleBarHeight = height
        NSLayoutConstraint.activate([
            hoverTitleBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            hoverTitleBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            hoverTitleBar.topAnchor.constraint(equalTo: root.topAnchor),
            height
        ])
        updateWindowControls()
    }

    func alignTitleBarWithWindowButtons() {
        guard let titleBarHeight, let root = contentView,
              let button = standardWindowButton(.closeButton), button.superview != nil,
              !button.bounds.isEmpty else { return }
        let center = root.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
        guard root.bounds.contains(center) else { return }
        let height = 2 * (root.bounds.maxY - center.y)
        if titleBarHeight.constant != height { titleBarHeight.constant = height }
    }

    func updatePreviewHover(at point: NSPoint?) {
        let hovering = point.flatMap { point in
            contentView.map { view in
                let local = view.convert(point, from: nil)
                return view.bounds.contains(local) && local.y >= Self.toolbarHeight
            }
        } == true
        guard hovering != pointerOverPreview else { return }
        pointerOverPreview = hovering
        updateWindowControls()
    }

    private func updateWindowControls() {
        let visible = pointerOverPreview
        if visible { alignTitleBarWithWindowButtons() }
        hoverTitleBar.isHidden = !visible
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = !visible
        }
    }

    func placeOnActiveScreen() {
        let pointer = NSEvent.mouseLocation
        let screen = NSApp.keyWindow?.screen ?? NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        guard let available = screen?.visibleFrame.insetBy(dx: 20, dy: 16),
              available.width > 0, available.height > 0 else {
            minSize = Self.minimumSize
            setContentSize(Self.defaultSize)
            center()
            return
        }
        let width = min(Self.defaultSize.width, available.width)
        let height = min(Self.defaultSize.height, available.height)
        minSize = NSSize(width: min(Self.minimumSize.width, width), height: min(Self.minimumSize.height, height))
        let offset = CGFloat(NSApp.orderedWindows.filter { $0 is EditorWindow && $0.isVisible }.count % 5) * 22
        setFrame(NSRect(x: min(available.midX - width / 2 + offset, available.maxX - width),
                        y: max(available.midY - height / 2 - offset, available.minY),
                        width: width, height: height), display: false)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .otherMouseDown, .scrollWheel:
            updatePreviewHover(at: event.locationInWindow)
        case .flagsChanged:
            onModifiersChanged?(event.modifierFlags)
        default: break
        }
        super.sendEvent(event)
    }
}

@MainActor
private final class EditorRootView: FileDropView {
    private var tracking: NSTrackingArea?

    override func layout() {
        super.layout()
        (window as? EditorWindow)?.alignTitleBarWithWindowButtons()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) { (window as? EditorWindow)?.updatePreviewHover(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { (window as? EditorWindow)?.updatePreviewHover(at: nil) }
}

@MainActor
private final class EditorTitleBar: NSVisualEffectView {
    let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .titlebar
        blendingMode = .withinWindow
        state = .active
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.setAccessibilityElement(false)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -200)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}

@MainActor
private final class EditorExportToolbar: Kap2SurfaceStack {
    private let sizeOptions: NSStackView
    private let exportActions: NSStackView
    private let sizeButton = Kap2ActionButton()
    private let popover = NSPopover()
    private var compact = false

    init(sizeOptions: NSStackView, exportActions: NSStackView) {
        self.sizeOptions = sizeOptions
        self.exportActions = exportActions
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        spacing = 8
        style(cornerRadius: 0, showsBorder: false)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sizeButton.title = L10n.text("editor.sizeOptions")
        sizeButton.controlSize = .small
        sizeButton.target = self
        sizeButton.action = #selector(showOptions)
        sizeButton.isHidden = true
        popover.behavior = .transient
        for view in [sizeOptions, sizeButton, spacer, exportActions] { addArrangedSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        let expandedWidth = sizeOptions.fittingSize.width + exportActions.fittingSize.width
            + edgeInsets.left + edgeInsets.right + 2 * spacing
        // Switch before AppKit clamps resizing to the expanded group's minimum width.
        let needsCompactBar = bounds.width < max(840, expandedWidth + 2 * spacing)
        if needsCompactBar != compact {
            compact = needsCompactBar
            sizeButton.isHidden = !compact
            if compact {
                removeArrangedSubview(sizeOptions)
                sizeOptions.removeFromSuperview()
            } else {
                closeOptions()
                sizeOptions.removeFromSuperview()
                insertArrangedSubview(sizeOptions, at: 0)
            }
        }
        super.layout()
    }

    func closeOptions() {
        if popover.isShown { popover.performClose(nil) }
    }

    @objc private func showOptions() {
        guard compact, !popover.isShown else { return }
        sizeOptions.removeFromSuperview()
        let panel = NSStackView(views: [sizeOptions])
        let inset: CGFloat = 14
        panel.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        let size = panel.fittingSize
        panel.frame = NSRect(origin: .zero, size: size)
        let controller = NSViewController()
        controller.view = panel
        popover.contentViewController = controller
        popover.contentSize = size
        popover.show(relativeTo: sizeButton.bounds, of: sizeButton, preferredEdge: .maxY)
    }
}

@MainActor
private final class HoverPreviewStack: Kap2SurfaceStack {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
