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
    private let preview = CropPreview(frame: .zero)
    private let cropStatus = NSTextField(labelWithString: "Full Frame")
    private var videoSize = CGSize.zero
    private var crop: CGRect?
    private let timeline = EditorTimeline(frame: .zero)
    private let playback = NSButton()
    private let mute = NSButton()
    private var wantsPlayback = false
    private var muteAudio = false
    private var hasAudio = false
    private let position = NSTextField(labelWithString: "0:00.00")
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
    private let loopExport = NSButton(checkboxWithTitle: "Loop", target: nil, action: nil)
    private var loopOverride: Bool?
    private let scales = [100, 75, 50, 33, 25, 20, 10]
    private var exportScale = 1.0
    private var exportFPS = 30
    private var sourceFPS = 30
    private let exportButton = NSButton()
    private weak var editorContent: NSView?
    private let resultView = ExportResultView(frame: .zero)
    private let editorNotice = NSTextField(wrappingLabelWithString: "")
    private let gifEstimate = NSTextField(labelWithString: "Loading…")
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
        let crop: CGRect?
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
            contentRect: CGRect(x: 0, y: 0, width: 760, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        setCenteredWindowTitle("Editor", on: window)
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
            refreshExportSize()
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
        mute.target = self
        mute.action = #selector(toggleMute)
        window.onSpace = { [weak self] in
            guard let self, self.duration > 0, self.resultView.isHidden else { return false }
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
        let playbackRow = NSStackView(views: [playback, mute, position, spacer, selection])
        playbackRow.spacing = 10

        formatPicker.addItems(withTitles: VideoExport.allCases.map(\.title))
        formatPicker.setAccessibilityLabel("Export Format")
        formatPicker.target = self
        formatPicker.action = #selector(formatChanged)
        destinationPicker.setAccessibilityLabel("Export Destination")
        destinationPicker.target = self
        destinationPicker.action = #selector(destinationChanged)
        editPluginButton.target = self
        editPluginButton.action = #selector(showEditPlugins)
        updateControl(editPluginButton, symbol: "plus", title: "Add Edit Plugin")
        exportButton.title = "Convert"
        exportButton.bezelStyle = .rounded
        exportButton.keyEquivalent = ""
        exportButton.target = self
        exportButton.action = #selector(saveSelectedFormat)
        let exportRow = NSStackView(views: [editPluginButton, formatPicker, destinationPicker, exportButton])
        exportRow.alignment = .centerY
        exportRow.spacing = 8
        for popup in [formatPicker, destinationPicker, scalePicker] { popup.controlSize = .small }
        destinationPicker.widthAnchor.constraint(lessThanOrEqualToConstant: 143).isActive = true
        editorNotice.maximumNumberOfLines = 2
        editorNotice.lineBreakMode = .byTruncatingMiddle
        editorNotice.textColor = .secondaryLabelColor

        for (field, label, width) in [
            (widthField, "Export Width", 58.0), (heightField, "Export Height", 58.0), (fpsField, "Export Frame Rate", 40.0)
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
        scalePicker.setAccessibilityLabel("Export Scale")
        scalePicker.target = self
        scalePicker.action = #selector(scaleChanged)
        loopExport.state = .on
        loopExport.target = self
        loopExport.action = #selector(loopChanged)
        let sizeOptions = NSStackView(views: [
            NSTextField(labelWithString: "Size"), widthField, NSTextField(labelWithString: "×"), heightField,
            scalePicker, NSTextField(labelWithString: "FPS"), fpsField, loopExport
        ])
        sizeOptions.alignment = .centerY
        sizeOptions.spacing = 7
        gifEstimate.textColor = .secondaryLabelColor
        gifEstimate.maximumNumberOfLines = 2
        let exportControls = NSStackView(views: [sizeOptions, exportRow, gifEstimate, editorNotice])
        exportControls.orientation = .vertical
        exportControls.alignment = .leading
        exportControls.spacing = 7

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
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            preview.widthAnchor.constraint(equalTo: content.widthAnchor),
            preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            controls.widthAnchor.constraint(equalTo: content.widthAnchor),
            resultView.topAnchor.constraint(equalTo: content.topAnchor),
            resultView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            resultView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            resultView.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])
        NSLayoutConstraint.activate([
            playbackRow.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -32),
            timeline.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -32),
            timeline.heightAnchor.constraint(equalToConstant: 32),
            exportControls.widthAnchor.constraint(lessThanOrEqualTo: controls.widthAnchor, constant: -32),
            editorNotice.widthAnchor.constraint(lessThanOrEqualTo: controls.widthAnchor, constant: -32)
        ])
        timeline.onEdit = { [weak self] part, seconds in self?.editTimeline(part, seconds: seconds) }
        timeline.onHover = { [weak self] seconds in self?.showHoverFrame(at: seconds) }
        timeline.onDrag = { [weak self] part, dragging in
            guard let self else { return }
            if !dragging && part != .playhead { self.wantsPlayback = true }
            self.syncPlayback()
        }
        setupHoverPreview()
        reloadDestinations()
        refreshExportActions()
        playbackObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 15), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.duration > 0 else { return }
                if self.timeline.draggedPart == nil { self.setPosition(time.seconds) }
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
                self.syncPlayback(rewind: true)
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
    }

    required init?(coder: NSCoder) { nil }

    func showRecording(_ url: URL, onReady: (() -> Void)? = nil) {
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
        let filename = url.lastPathComponent
        if let window {
            let isKapRecording = url.deletingLastPathComponent() == RecordingLibrary.recordingsDirectory
                && filename.hasPrefix("Kap2-")
            setCenteredWindowTitle(isKapRecording ? String(filename.dropFirst(5)) : filename, on: window)
        }
        estimateTask?.cancel()
        showHoverFrame(at: nil)
        hoverGenerator = nil
        resultView.clearPreview()
        resultView.isHidden = true
        editorContent?.isHidden = false
        retryRequest = nil
        wantsPlayback = true
        hasAudio = false
        gifEstimate.stringValue = "Loading…"
        videoSize = .zero
        duration = 0
        preview.setVideoSize(.zero)
        source = url
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        player.pause()
        player.replaceCurrentItem(with: item)
        refreshExportActions()
        timeline.reset(duration: 0)
        setPosition(0)
        selection.stringValue = "Loading…"
        updatePlaybackButton()
        updateMuteButton()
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
                let nominalFPS = Double((try? await track.load(.nominalFrameRate)) ?? 30)
                let hasAudio = (try? await asset.loadTracks(withMediaType: .audio).isEmpty) == false
                guard player.currentItem === item else { return }
                guard length.isFinite, length > 0 else {
                    selection.stringValue = "Invalid video duration"
                    return
                }
                videoSize = geometry.size
                self.hasAudio = hasAudio
                muteAudio = saved.muteAudio ?? false
                preview.setVideoSize(videoSize)
                duration = length
                timeline.reset(duration: length, start: saved.start, end: saved.end)
                preview.restoreCrop(saved.crop)
                let format = VideoExport(rawValue: saved.format) ?? .mp4
                formatPicker.selectItem(at: VideoExport.allCases.firstIndex(of: format) ?? 0)
                sourceFPS = nominalFPS.isFinite && nominalFPS > 0 ? Int(min(240, nominalFPS.rounded())) : 30
                exportFPS = boundedFPS(saved.exportFPS ?? (format == .gif ? saved.gifFPS : sourceFPS))
                let longestSide = max(exportArea.width, exportArea.height)
                exportScale = boundedScale(saved.exportScale ?? (format == .gif ? min(1, Double(saved.gifSide) / longestSide) : 1))
                editPlugin = saved.editPlugin
                loopOverride = saved.exportLoops
                loopExport.state = (loopOverride ?? AppOptions.shared.loopExports) ? .on : .off
                updateEditPluginButton()
                reloadDestinations(preferred: saved.exportDestination)
                refreshExportSize()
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
                updateMuteButton()
                syncPlayback()
                scheduleGIFEstimate()
                refreshExportActions()
                onReady?()
            } catch {
                if player.currentItem === item {
                    selection.stringValue = "Could not load video"
                }
            }
        }
    }

    @objc private func libraryIssue() { refreshExportActions() }

    private func persistEdits() {
        guard !restoring, duration > 0, let entryID else { return }
        library.updateSettings(entryID, EditSettings(start: timeline.start, end: timeline.end, crop: crop,
            format: selectedFormat.rawValue, gifSide: gifSettings.longestSide, gifFPS: exportFPS,
            muteAudio: muteAudio ? true : nil, exportScale: exportScale, exportFPS: exportFPS,
            exportDestination: selectedDestination.key, editPlugin: editPlugin, exportLoops: loopOverride))
    }

    @objc private func resetCrop() { preview.resetCrop() }

    private var exportArea: CGSize { crop?.size ?? videoSize }

    private var outputSize: ExportSize {
        let area = exportArea
        func dimension(_ value: CGFloat) -> Int {
            let pixels = max(2, Int((value * exportScale).rounded()))
            return selectedFormat.isAnimatedImage ? pixels : max(2, pixels - pixels % 2)
        }
        return ExportSize(width: dimension(area.width), height: dimension(area.height))
    }

    private func boundedScale(_ scale: Double) -> Double {
        let area = exportArea
        let shortest = max(min(area.width, area.height), 1)
        return scale.isFinite ? min(1, max(2 / shortest, scale)) : 1
    }

    private func boundedFPS(_ value: Int) -> Int { min(max(1, sourceFPS), max(min(5, sourceFPS), value)) }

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
                let sourceSize = field === widthField ? exportArea.width : exportArea.height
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
        for title in ["Save to Disk", "Copy to Clipboard", "Open With…"] + services.map(\.title) {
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
        updateEditPluginButton()
        persistEdits()
    }

    private func updateEditPluginButton() {
        let service = KapPlugins.shared.service(editPlugin, kind: .edit)
        editPlugin = service?.id
        updateControl(editPluginButton, symbol: service == nil ? "plus" : "wand.and.stars",
                      title: service.map { "Edit Plugin: " + $0.title } ?? "Add Edit Plugin")
    }

    @objc private func showEditPlugins() {
        let menu = NSMenu()
        let none = NSMenuItem(title: "None", action: #selector(pickEditPlugin(_:)), keyEquivalent: "")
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
        let manage = NSMenuItem(title: "Manage Plugins…", action: #selector(managePlugins), keyEquivalent: "")
        manage.target = self
        menu.addItem(manage)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: editPluginButton.bounds.minY), in: editPluginButton)
    }

    @objc private func pickEditPlugin(_ item: NSMenuItem) {
        editPlugin = item.representedObject as? String
        updateEditPluginButton()
        persistEdits()
    }

    @objc private func managePlugins() { KapPluginsWindow.shared.present() }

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
            crop: crop, muteAudio: muteAudio,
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
        editorNotice.stringValue = library.lastError ?? (exportTask != nil && resultView.isHidden ? "Finishing the previous export…" : "")
        editorNotice.isHidden = editorNotice.stringValue.isEmpty
    }

    private func chooseDestination(_ request: ExportRequest) {
        guard let window, let item = player.currentItem, exportTask == nil, !selectingDestination else { return }
        showHoverFrame(at: nil)
        let filename = request.source.deletingPathExtension().lastPathComponent + "-edited." + request.format.fileExtension
        let cacheDirectory = URL.cachesDirectory.appending(path: "Kap2/Exports/\(UUID().uuidString)", directoryHint: .isDirectory)
        let cachedFile = cacheDirectory.appending(path: filename)
        if request.destination == .application {
            let panel = NSOpenPanel()
            panel.title = "Open Export With"
            panel.prompt = "Choose"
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

    private func export(_ request: ExportRequest, to destination: URL, application: URL? = nil) {
        retryRequest = request
        showHoverFrame(at: nil)
        editorContent?.isHidden = true
        resultView.isHidden = false
        resultView.begin(format: request.format)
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
            self?.resultView.updateProgress(message, fraction)
            let formatted = fraction.map { " · " + $0.formatted(.percent.precision(.fractionLength(0))) } ?? ""
            history.progress(historyID, detail: message + formatted)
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
                var crop = request.crop
                if let service = KapPlugins.shared.service(request.editPlugin, kind: .edit) {
                    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false,
                                                            attributes: [.posixPermissions: 0o700])
                    let input = workspace.appending(path: "input.mp4")
                    let edited = workspace.appending(path: "edited.mp4")
                    try await VideoExport.mp4.write(source: source, destination: input, range: range, crop: crop,
                                                      muteAudio: request.muteAudio, size: request.size, fps: request.fps)
                    try await KapPlugins.shared.edit(service, input: input, output: edited, format: request.format,
                        size: request.size, fps: request.fps, duration: range.duration.seconds,
                        muteAudio: request.muteAudio, loops: request.loops, progress: progress)
                    source = edited
                    let asset = AVURLAsset(url: edited)
                    let length = try await asset.load(.duration)
                    guard length.seconds.isFinite, length.seconds > 0 else {
                        throw KapPluginError("\(service.title) did not produce a playable MP4 file.")
                    }
                    range = CMTimeRange(start: .zero, duration: length)
                    crop = nil
                } else if request.editPlugin != nil {
                    throw KapPluginError("The selected edit plugin is unavailable.")
                }
                try await request.format.write(source: source, destination: destination, range: range,
                                                gifSettings: GIFSettings(lossy: request.lossyGIF), crop: crop,
                                                muteAudio: request.muteAudio, size: request.size, fps: request.fps, loops: request.loops)
                try Task.checkCancellation()
                var status: String?
                switch request.destination {
                case .disk: break
                case .clipboard:
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    guard pasteboard.writeObjects([destination as NSURL]) else {
                        throw KapPluginError("Could not copy the exported file.")
                    }
                    status = "Copied to Clipboard"
                case .application:
                    if let application {
                        let configuration = NSWorkspace.OpenConfiguration()
                        _ = try await NSWorkspace.shared.open([destination], withApplicationAt: application,
                                                               configuration: configuration)
                        status = "Opened in \(application.deletingPathExtension().lastPathComponent)"
                    }
                case .plugin(let id):
                    guard let service = KapPlugins.shared.service(id, kind: .share) else {
                        throw KapPluginError("The selected share plugin is unavailable.")
                    }
                    let exportSource = source
                    let exportRange = range
                    let exportCrop = crop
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
                                crop: exportCrop, muteAudio: request.muteAudio, size: request.size, fps: request.fps, loops: request.loops)
                            return alternateFile
                        }
                        alternatives[alternate] = converted
                        return try await converted.value
                    }
                    status = "Completed · \(service.title)"
                }
                completed = true
                history.finish(historyID, status: .completed, detail: status)
                AppOptions.shared.track(.exportCompleted)
                if !resultView.isHidden { resultView.show(destination, format: request.format, status: status) }
            } catch {
                let canceled = Task.isCancelled || error is CancellationError
                history.finish(historyID, status: canceled ? .canceled : .failed,
                               detail: canceled ? nil : error.localizedDescription)
                if !canceled { AppOptions.shared.track(.exportFailed) }
                if !resultView.isHidden {
                    resultView.fail(canceled ? "Export canceled" : "Export failed. \(error.localizedDescription)")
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
        refreshExportActions()
        syncPlayback()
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

    @objc private func windowLostFocus() {
        showHoverFrame(at: nil)
        player.pause()
        resultView.pause()
        updatePlaybackButton()
    }

    @objc private func windowGainedFocus() { syncPlayback() }

    @objc private func windowClosing() {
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
                      title: player.rate != 0 ? "Pause" : "Play Selection")
        playback.isEnabled = duration > 0
    }

    @objc private func togglePlayback() {
        guard duration > 0 else { return }
        wantsPlayback.toggle()
        syncPlayback()
    }

    private func syncPlayback(rewind: Bool = false) {
        if wantsPlayback, duration > 0, window?.isKeyWindow == true, timeline.draggedPart == nil,
           resultView.isHidden, !selectingDestination {
            let current = player.currentTime().seconds
            if rewind || !current.isFinite || current < timeline.start - 0.02 || current >= timeline.end {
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
        let title = selectedFormat.isAnimatedImage ? "\(selectedFormat.title) Has No Audio"
            : !hasAudio ? "No Audio" : quiet ? "Unmute Audio" : "Mute Audio"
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
private final class EditorWindow: NSWindow {
    var onSpace: (() -> Bool)?
    var onEscape: (() -> Bool)?

    override func sendEvent(_ event: NSEvent) {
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
