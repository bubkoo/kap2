import AppKit
import AVFoundation
import Carbon.HIToolbox

@MainActor
final class Editor: NSWindowController {
    var onImport: (([URL]) -> Void)?
    private let library = RecordingLibrary.shared
    private var entryID: UUID?
    private var restoring = false
    private let player = AVPlayer()
    private let preview = VideoPreview(frame: .zero)
    private var videoSize = CGSize.zero
    private let timeline = EditorTimeline(frame: .zero)
    private let playback = NSButton()
    private let mute = NSButton()
    private let loopPlayback = NSButton()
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
    private let formatPicker = NSPopUpButton()
    private let destinationPicker = NSPopUpButton()
    private let editPluginButton = NSButton()
    private let widthField = NSTextField()
    private let heightField = NSTextField()
    private let scalePicker = NSPopUpButton()
    private let fpsField = NSTextField()
    private let loopExport = NSButton(checkboxWithTitle: L10n.text("export.loop"), target: nil, action: nil)
    private var loopOverride: Bool?
    private let scales = [100, 75, 50, 33, 25, 20, 10]
    private var exportScale = 1.0
    private var exportFPS = 30
    private var sourceFPS = VideoTimecode.defaultFrameRate
    private let exportButton = NSButton()
    private weak var editorContent: NSView?
    private weak var exportToolbar: EditorExportToolbar?
    private var playbackOverlay: NSStackView?
    private weak var playbackRow: NSStackView?
    private weak var editorInfo: NSStackView?
    private let resultView = ExportResultView(frame: .zero)
    private let editorNotice = NSTextField(wrappingLabelWithString: "")
    private let gifEstimate = NSTextField(labelWithString: L10n.text("common.loading"))
    private var estimateTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var activeHistoryExport: UUID?
    private var lastExportDirectory: URL?
    private var preferredExportFolder = AppOptions.shared.exportFolder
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
    private var retryRequest: ExportRequest?
    private var selectingDestination = false
    private var source: URL?
    private var duration = 0.0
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
        window.onSpace = { [weak self] in
            guard let self, self.duration > 0, self.resultView.isHidden,
                  self.window?.firstResponder !== self.loopPlayback else { return false }
            self.togglePlayback()
            return true
        }
        window.onEscape = { [weak self] in self?.resultView.handleEscape() == true }
        updatePlaybackButton()
        updateMuteButton()
        position.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        selection.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        selection.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let playbackRow = NSStackView(views: [playback, mute, loopPlayback, position, spacer, selection])
        self.playbackRow = playbackRow
        playbackRow.spacing = 10
        playbackRow.alignment = .centerY
        playbackRow.isHidden = true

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
        exportButton.bezelStyle = .rounded
        exportButton.keyEquivalent = ""
        exportButton.target = self
        exportButton.action = #selector(saveSelectedFormat)
        let exportRow = NSStackView(views: [editPluginButton, formatPicker, destinationPicker, exportButton])
        exportRow.alignment = .centerY
        exportRow.spacing = 8
        for popup in [formatPicker, destinationPicker, scalePicker] { popup.controlSize = .small }
        editPluginButton.controlSize = .small
        exportButton.controlSize = .small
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
        controls.spacing = 2
        controls.edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 0, right: 10)
        controls.wantsLayer = true
        controls.layer?.cornerRadius = 13
        controls.translatesAutoresizingMaskIntoConstraints = false
        playbackOverlay = controls
        preview.addSubview(controls)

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

        let content = NSStackView(views: [preview, toolbar])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 0
        content.translatesAutoresizingMaskIntoConstraints = false
        let root = EditorRootView()
        root.onDrop = { [weak self] urls in self?.onImport?(urls) }
        root.addSubview(content)
        editorContent = content
        resultView.isHidden = true
        resultView.translatesAutoresizingMaskIntoConstraints = false
        resultView.onBack = { [weak self] in self?.backToEditing() }
        resultView.onCancel = { [weak self] in self?.exportTask?.cancel() }
        resultView.onRetry = { [weak self] in
            guard let self, let request = self.retryRequest else { return }
            self.chooseDestination(request)
        }
        root.addSubview(resultView)
        window.contentView = root
        window.installTitleBar(in: root)
        window.onPreviewHover = { [weak self] in self?.refreshPlaybackOverlay() }
        let resultInset = EditorWindow.resultInset
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            preview.widthAnchor.constraint(equalTo: content.widthAnchor),
            preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            toolbar.widthAnchor.constraint(equalTo: content.widthAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: EditorWindow.toolbarHeight),
            resultView.topAnchor.constraint(equalTo: window.titleBarBottomAnchor, constant: resultInset),
            resultView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -resultInset),
            resultView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: resultInset),
            resultView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -resultInset)
        ])
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: preview.leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: preview.trailingAnchor, constant: -12),
            controls.bottomAnchor.constraint(equalTo: preview.bottomAnchor, constant: -4),
            playbackRow.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -20),
            timeline.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -20),
            timeline.heightAnchor.constraint(equalToConstant: 32),
            info.leadingAnchor.constraint(equalTo: controls.leadingAnchor),
            info.trailingAnchor.constraint(lessThanOrEqualTo: controls.trailingAnchor),
            info.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -8),
            gifEstimate.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            editorNotice.widthAnchor.constraint(lessThanOrEqualToConstant: 340)
        ])
        timeline.onEdit = { [weak self] part, seconds in self?.editTimeline(part, seconds: seconds) }
        timeline.onHover = { [weak self] seconds in self?.showHoverFrame(at: seconds) }
        timeline.onDrag = { [weak self] part, dragging in
            guard let self else { return }
            if !dragging && part != .playhead { self.wantsPlayback = true }
            self.syncPlayback()
            self.refreshPlaybackOverlay()
        }
        timeline.onFocusChange = { [weak self] in self?.refreshPlaybackOverlay() }
        setupHoverPreview(above: controls)
        reloadDestinations()
        refreshExportActions()
        playbackObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 15), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.duration > 0 else { return }
                if self.timeline.draggedPart == nil && !self.reachedPlaybackEnd { self.setPosition(time.seconds) }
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
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosing(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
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
    }

    required init?(coder: NSCoder) { nil }

    func showRecording(_ url: URL, onReady: (() -> Void)? = nil) {
        exportToolbar?.closeOptions()
        persistEdits()
        do { try library.flush() } catch { library.report(error) }
        let entry: RecordingEntry
        do {
            entry = try library.register(url)
        } catch {
            let alert = NSAlert()
            alert.messageText = L10n.text("editor.openError")
            alert.informativeText = L10n.describe(error)
            alert.runModal()
            return
        }
        let opensNewResult = entryID != entry.id || window?.isVisible != true
        restoring = true
        entryID = entry.id
        let saved = library.settings(entry.id)
        let filename = url.lastPathComponent
        if let window = window as? EditorWindow {
            window.restoreEditingLayout()
            if opensNewResult { window.placeOnActiveScreen() }
            let isKapRecording = url.deletingLastPathComponent() == RecordingLibrary.recordingsDirectory
                && filename.hasPrefix("Kap2-")
            window.setEditorTitle(isKapRecording ? String(filename.dropFirst(5)) : filename)
        }
        estimateTask?.cancel()
        showHoverFrame(at: nil)
        hoverGenerator = nil
        resultView.clearPreview()
        resultView.isHidden = true
        editorContent?.isHidden = false
        retryRequest = nil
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
        timeline.reset(duration: 0)
        setPosition(0)
        selection.stringValue = L10n.text("common.loading")
        updatePlaybackButton()
        updateMuteButton()
        NSApp.setActivationPolicy(.regular)
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)

        Task {
            do {
                let length = try await asset.load(.duration).seconds
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    if player.currentItem === item { selection.stringValue = L10n.text("editor.loadTrackError") }
                    return
                }
                let geometry = try await VideoGeometry.load(track)
                let nominalFPS = Double((try? await track.load(.nominalFrameRate)) ?? 0)
                let hasAudio = (try? await asset.loadTracks(withMediaType: .audio).isEmpty) == false
                guard player.currentItem === item else { return }
                guard length.isFinite, length > 0 else {
                    selection.stringValue = L10n.text("editor.invalidDuration")
                    return
                }
                videoSize = geometry.size
                preview.sourceSize = geometry.size
                self.hasAudio = hasAudio
                muteAudio = saved.muteAudio ?? false
                duration = length
                timeline.reset(duration: length, start: saved.start, end: saved.end)
                let format = VideoExport(rawValue: saved.format) ?? .mp4
                formatPicker.selectItem(at: VideoExport.allCases.firstIndex(of: format) ?? 0)
                sourceFPS = entry.frameRate ?? VideoTimecode.nominalRate(nominalFPS)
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
                onReady?()
            } catch {
                if player.currentItem === item {
                    selection.stringValue = L10n.text("editor.loadError")
                }
            }
        }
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

    @objc private func destinationChanged() { persistEdits() }
    @objc private func loopChanged() {
        loopOverride = loopExport.state == .on
        scheduleGIFEstimate()
        persistEdits()
    }

    @objc private func optionsChanged() {
        let options = AppOptions.shared
        if preferredExportFolder != options.exportFolder {
            preferredExportFolder = options.exportFolder
            lastExportDirectory = nil
        }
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

    @objc private func saveSelectedFormat() {
        guard let source, duration > 0 else { return }
        window?.makeFirstResponder(nil)
        chooseDestination(ExportRequest(source: source, format: selectedFormat,
            range: CMTimeRange(start: time(timeline.start), end: time(timeline.end)),
            size: outputSize, fps: exportFPS, loops: loopExport.state == .on, lossyGIF: AppOptions.shared.lossyGIF,
            muteAudio: muteAudio,
            destination: selectedDestination, editPlugin: editPlugin))
    }

    private func refreshExportActions() {
        let canExport = duration > 0 && exportTask == nil && !selectingDestination
        for control in [formatPicker, destinationPicker, editPluginButton, widthField, heightField, scalePicker, fpsField, loopExport] {
            control.isEnabled = duration > 0
        }
        exportButton.isEnabled = canExport
        loopExport.isHidden = !selectedFormat.isAnimatedImage
        gifEstimate.isHidden = selectedFormat != .gif
        editorNotice.stringValue = library.lastError ?? (exportTask != nil && resultView.isHidden ? L10n.text("export.finishingPrevious") : "")
        editorNotice.isHidden = editorNotice.stringValue.isEmpty
        editorInfo?.isHidden = gifEstimate.isHidden && editorNotice.isHidden
    }

    private func chooseDestination(_ request: ExportRequest) {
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
        let panel = NSSavePanel()
        panel.allowedContentTypes = [request.format.contentType]
        panel.canCreateDirectories = true
        if preferredExportFolder == RecordingLibrary.recordingsDirectory {
            try? FileManager.default.createDirectory(at: preferredExportFolder, withIntermediateDirectories: true)
        }
        panel.directoryURL = lastExportDirectory ?? preferredExportFolder
        panel.nameFieldStringValue = filename
        selectingDestination = true
        syncPlayback()
        refreshExportActions()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.selectingDestination = false
            if response == .OK, self.player.currentItem === item, let destination = panel.url {
                self.lastExportDirectory = destination.deletingLastPathComponent()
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

    private func export(_ request: ExportRequest, to destination: URL, application: URL? = nil) {
        exportToolbar?.closeOptions()
        retryRequest = request
        showHoverFrame(at: nil)
        editorContent?.isHidden = true
        resultView.isHidden = false
        resultView.begin(format: request.format, size: request.size.size, filename: destination.lastPathComponent)
        (window as? EditorWindow)?.fitExportResult(resultView)
        syncPlayback()
        let historyID = UUID()
        let history = ExportHistory.shared
        activeHistoryExport = historyID
        history.begin(historyID, source: request.source, output: destination, format: request.format,
            cancel: { [weak self] in
                if self?.activeHistoryExport == historyID { self?.exportTask?.cancel() }
            },
            retry: { [weak self] in
                guard let self, exportTask == nil, !selectingDestination else { return }
                if source?.standardizedFileURL == request.source.standardizedFileURL {
                    window?.makeKeyAndOrderFront(nil)
                    chooseDestination(request)
                } else {
                    showRecording(request.source) { [weak self] in self?.chooseDestination(request) }
                }
            })
        let progress: KapPluginHost.Progress = { [weak self] message, fraction in
            guard let self, activeHistoryExport == historyID, exportTask?.isCancelled == false else { return }
            let fraction = fraction.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
            let detail = fraction.map { message + " · " + $0.formatted(.percent.precision(.fractionLength(0))) } ?? message
            resultView.updateProgress(detail, fraction: fraction)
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
                try VideoExport.validateDestination(destination, for: request.source)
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
                let status = try await Self.completeExport(writing: {
                    try await request.format.write(source: source, destination: destination, range: range,
                                                    gifSettings: GIFSettings(lossy: request.lossyGIF),
                                                    muteAudio: request.muteAudio, size: request.size,
                                                    fps: request.fps, loops: request.loops, progress: encodingProgress)
                }, delivering: request.destination == .disk ? nil : deliver)
                completed = true
                history.finish(historyID, status: .completed, localizedDetail: status)
                if !resultView.isHidden { resultView.show(destination, format: request.format, status: status?.localized) }
            } catch {
                let canceled = Task.isCancelled || error is CancellationError
                history.finish(historyID, status: canceled ? .canceled : .failed,
                               localizedDetail: canceled ? nil : .init("common.verbatim", error: error))
                if !resultView.isHidden {
                    resultView.fail(canceled ? L10n.text("export.canceled") : L10n.text("export.failed", ["detail": L10n.describe(error)]))
                }
            }
        }
    }

    private func backToEditing() {
        exportTask?.cancel()
        retryRequest = nil
        resultView.clearPreview()
        resultView.isHidden = true
        editorContent?.isHidden = false
        (window as? EditorWindow)?.restoreEditingLayout()
        refreshExportActions()
        syncPlayback()
    }

    private func setupHoverPreview(above controls: NSView) {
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
            hoverPreview.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -8),
            hoverImage.widthAnchor.constraint(equalToConstant: 160),
            hoverImage.heightAnchor.constraint(equalToConstant: 90)
        ])
    }

    private func refreshPlaybackOverlay() {
        let expanded = (window as? EditorWindow)?.pointerOverPreview == true
            || timeline.draggedPart != nil || timeline.hasKeyboardFocus
        playbackRow?.isHidden = !expanded
        timeline.showsControls = expanded
        playbackOverlay?.layer?.backgroundColor = expanded ? NSColor.black.withAlphaComponent(0.73).cgColor : nil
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
        (window as? EditorWindow)?.updatePreviewHover(at: nil)
        showHoverFrame(at: nil)
        player.pause()
        resultView.pause()
        updatePlaybackButton()
    }

    @objc private func windowGainedFocus() {
        if let window = window as? EditorWindow { window.updatePreviewHover(at: window.mouseLocationOutsideOfEventStream) }
        syncPlayback()
    }

    @objc private func windowClosing(_ notification: Notification) {
        kap2RestoreMenuBarModeIfIdle()
        guard (notification.object as? NSWindow) === window else { return }
        exportToolbar?.closeOptions()
        persistEdits()
        do { try library.flush() } catch { library.report(error) }
        estimateTask?.cancel()
        showHoverFrame(at: nil)
        player.pause()
        resultView.pause()
        updatePlaybackButton()
    }

    private func setPosition(_ seconds: Double) {
        guard seconds.isFinite else { return }
        timeline.position = seconds
        position.stringValue = timestamp(seconds)
    }

    private func editTimeline(_ part: EditorTimeline.Part, seconds: Double) {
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
        updateControl(playback, symbol: player.rate != 0 ? "pause.fill" : "play.fill",
                      title: player.rate != 0 ? L10n.text("editor.pause") : L10n.text("editor.playSelection"))
        playback.isEnabled = duration > 0
    }

    @objc private func togglePlayback() {
        guard duration > 0 else { return }
        wantsPlayback.toggle()
        syncPlayback()
    }

    @objc private func playbackLoopChanged() {
        let options = AppOptions.shared
        options.setLoopPlayback(loopPlayback.state == .on)
        loopPlayback.state = options.loopPlayback ? .on : .off
    }

    private func playbackDidEnd() {
        guard duration > 0, timeline.draggedPart == nil else { return }
        reachedPlaybackEnd = true
        if !AppOptions.shared.loopPlayback {
            wantsPlayback = false
            setPosition(timeline.end)
        }
        syncPlayback()
    }

    private func syncPlayback() {
        if wantsPlayback, duration > 0, window?.isKeyWindow == true, timeline.draggedPart == nil,
           resultView.isHidden, !selectingDestination {
            let current = player.currentTime().seconds
            if reachedPlaybackEnd || !current.isFinite || current < timeline.start - 0.02 || current >= timeline.end {
                seek(to: timeline.start)
            }
            player.play()
        } else {
            player.pause()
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
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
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
private final class EditorWindow: NSWindow {
    static let defaultSize = NSSize(width: 1040, height: 760)
    private static let minimumSize = NSSize(width: 540, height: 520)
    static let toolbarHeight: CGFloat = 48
    static let resultInset: CGFloat = 16

    var onSpace: (() -> Bool)?
    var onEscape: (() -> Bool)?
    var onPreviewHover: (() -> Void)?
    private(set) var pointerOverPreview = false
    private var showingExportResult = false
    private let hoverTitleBar = EditorTitleBar(frame: .zero)
    private var titleBarHeight: NSLayoutConstraint?
    private var editingLayout: (frame: CGRect, minimumSize: CGSize)?
    var titleBarBottomAnchor: NSLayoutYAxisAnchor { hoverTitleBar.bottomAnchor }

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
        onPreviewHover?()
    }

    private func updateWindowControls() {
        let visible = showingExportResult || pointerOverPreview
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
        setFrame(NSRect(x: available.midX - width / 2, y: available.midY - height / 2,
                        width: width, height: height), display: false)
    }

    func fitExportResult(_ result: ExportResultView) {
        showingExportResult = true
        updateWindowControls()
        guard editingLayout == nil, !styleMask.contains(.fullScreen),
              let screen = screen ?? NSScreen.main else { return }
        let available = screen.visibleFrame.insetBy(dx: 20, dy: 16)
        let horizontalInsets = 2 * Self.resultInset
        let verticalInsets = horizontalInsets + (titleBarHeight?.constant ?? 32)
        guard available.width > horizontalInsets, available.height > verticalInsets else { return }
        let insets = CGSize(width: horizontalInsets, height: verticalInsets)
        let size = result.preferredWindowSize(in: available.size, at: screen.backingScaleFactor, insets: insets)
        let (width, height) = (size.width, size.height)
        let x = min(max(frame.midX - width / 2, available.minX), available.maxX - width)
        let y = min(max(frame.midY - height / 2, available.minY), available.maxY - height)
        editingLayout = (frame, minSize)
        minSize = CGSize(width: min(width, ExportResultView.minimumSize.width + horizontalInsets),
                         height: min(height, ExportResultView.minimumSize.height + verticalInsets))
        setFrame(CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height), display: true)
    }

    func restoreEditingLayout() {
        showingExportResult = false
        updateWindowControls()
        guard let layout = editingLayout else { return }
        editingLayout = nil
        minSize = layout.minimumSize
        guard !styleMask.contains(.fullScreen) else { return }
        if NSScreen.screens.contains(where: { $0.frame.intersects(layout.frame) }) {
            setFrame(layout.frame, display: true)
        } else {
            placeOnActiveScreen()
        }
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .otherMouseDown, .scrollWheel:
            updatePreviewHover(at: event.locationInWindow)
        default: break
        }
        if event.type == .keyDown, attachedSheet == nil,
           event.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty {
            let action: (() -> Bool)? = switch Int(event.keyCode) {
            case kVK_Space: onSpace
            case kVK_Escape: onEscape
            default: nil
            }
            if let action, event.isARepeat || action() { return }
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
    private let sizeButton = NSButton()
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

@MainActor
private final class EditorTimeline: NSView {
    enum Part {
        case start, end, playhead
    }

    var onEdit: ((Part, Double) -> Void)?
    var onHover: ((Double?) -> Void)?
    var onDrag: ((Part, Bool) -> Void)?
    var onFocusChange: (() -> Void)?
    var showsControls = false { didSet { if oldValue != showsControls { needsDisplay = true } } }
    private(set) var hasKeyboardFocus = false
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
        setAccessibilityLabel(L10n.text("editor.trimTimeline"))
        setAccessibilityHelp(L10n.text("editor.trimHelp"))
    }

    override func accessibilityValue() -> Any? { position }
    override func accessibilityPerformIncrement() -> Bool { move(.playhead, direction: 1) }
    override func accessibilityPerformDecrement() -> Bool { move(.playhead, direction: -1) }

    override func draw(_ dirtyRect: NSRect) {
        let middle = bounds.midY
        let height: CGFloat = showsControls ? 12 : 4
        let track = CGRect(x: inset, y: middle - height / 2, width: trackWidth, height: height)
        NSColor.white.withAlphaComponent(0.32).setFill()
        NSBezierPath(roundedRect: track, xRadius: height / 2, yRadius: height / 2).fill()
        guard duration > 0 else { return }

        if !showsControls {
            let played = CGRect(x: x(start), y: track.minY, width: max(0, x(min(position, end)) - x(start)), height: height)
            accent.setFill()
            NSBezierPath(roundedRect: played, xRadius: 2, yRadius: 2).fill()
            return
        }

        let selection = CGRect(x: x(start), y: track.minY, width: x(end) - x(start), height: height)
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
        hasKeyboardFocus = true
        onFocusChange?()
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        hasKeyboardFocus = false
        onFocusChange?()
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
        }
        if let draggedPart {
            onDrag?(draggedPart, true)
        }
        if draggedPart == .playhead {
            edit(.playhead, to: seconds(at: point))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let draggedPart else { return }
        edit(draggedPart, to: seconds(at: localX(event) - dragOffset))
    }

    override func mouseUp(with event: NSEvent) {
        let part = draggedPart
        draggedPart = nil
        if let part { onDrag?(part, false) }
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
            position = max(start, min(end, seconds))
        }
        onEdit?(part, position)
    }
}
