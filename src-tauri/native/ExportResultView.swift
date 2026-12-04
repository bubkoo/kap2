import AppKit
import AVKit

@MainActor
final class ExportResultView: NSView {
    private static let footerHeight: CGFloat = 72
    private static let previewGap: CGFloat = 12
    private static let preferredPreviewLimit = CGSize(width: 640, height: 248)
    private static let minimumPreferredWindowAspectRatio: CGFloat = 7 / 5
    static let minimumSize = CGSize(width: 448, height: 88 + footerHeight + previewGap)

    private let previewArea = NSView()
    private let media = NSView()
    private let video = AVPlayerView()
    private let image = NSImageView()
    private let progress = NSProgressIndicator()
    private let activity = NSProgressIndicator()
    private let progressStatus = NSTextField(labelWithString: "")
    private let progressPanel = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private let fileSize = NSTextField(labelWithString: "")
    private let actions = NSStackView()
    private let cancel = Kap2ActionButton()
    private let retry = Kap2ActionButton()
    private var url: URL?
    private var previewTask: Task<Void, Never>?
    private var outputPixels = CGSize.zero
    private var animatedImage = false

    var onBack: (() -> Void)?
    var onCancel: (() -> Void)?
    var onRetry: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let back = Kap2ActionButton(title: L10n.text("export.backToEditing"), target: self, action: #selector(goBack))
        back.toolTip = DesktopShortcut.escape.tooltip(back.title)
        back.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
        back.imagePosition = .imageLeading
        back.bezelStyle = .rounded
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        cancel.title = L10n.text("export.cancel")
        cancel.toolTip = DesktopShortcut.escape.tooltip(cancel.title)
        cancel.target = self
        cancel.action = #selector(cancelExport)
        retry.title = L10n.text("common.retry")
        retry.target = self
        retry.action = #selector(retryExport)
        previewArea.addSubview(media)
        media.wantsLayer = true
        media.layer?.cornerRadius = 14
        media.layer?.masksToBounds = true
        video.controlsStyle = .inline
        video.videoGravity = .resizeAspect
        image.imageScaling = .scaleProportionallyDown
        image.animates = true
        for view in [video as NSView, image] {
            view.translatesAutoresizingMaskIntoConstraints = false
            media.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: media.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: media.trailingAnchor),
                view.topAnchor.constraint(equalTo: media.topAnchor),
                view.bottomAnchor.constraint(equalTo: media.bottomAnchor)
            ])
        }
        progress.isIndeterminate = false
        progress.isDisplayedWhenStopped = true
        progress.minValue = 0
        progress.maxValue = 1
        activity.isIndeterminate = true
        activity.isDisplayedWhenStopped = false
        progressStatus.alignment = .center
        progressStatus.lineBreakMode = .byTruncatingTail
        progressPanel.orientation = .vertical
        progressPanel.alignment = .centerX
        progressPanel.spacing = 12
        progressPanel.addArrangedSubview(progressStatus)
        for indicator in [progress, activity] {
            indicator.style = .bar
            indicator.setAccessibilityLabel(L10n.text("export.status.exporting"))
            progressPanel.addArrangedSubview(indicator)
            let width = indicator.widthAnchor.constraint(equalToConstant: 240)
            width.priority = .defaultHigh
            width.isActive = true
        }
        progressPanel.isHidden = true
        progressPanel.translatesAutoresizingMaskIntoConstraints = false
        previewArea.addSubview(progressPanel)
        NSLayoutConstraint.activate([
            progressPanel.centerXAnchor.constraint(equalTo: previewArea.centerXAnchor),
            progressPanel.centerYAnchor.constraint(equalTo: previewArea.centerYAnchor),
            progressPanel.leadingAnchor.constraint(greaterThanOrEqualTo: previewArea.leadingAnchor, constant: 16),
            progressPanel.trailingAnchor.constraint(lessThanOrEqualTo: previewArea.trailingAnchor, constant: -16),
            progressStatus.widthAnchor.constraint(equalTo: progressPanel.widthAnchor)
        ])

        status.lineBreakMode = .byTruncatingMiddle
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fileSize.textColor = .secondaryLabelColor
        fileSize.setContentHuggingPriority(.required, for: .horizontal)
        fileSize.setContentCompressionResistancePriority(.required, for: .horizontal)
        let metadata = NSStackView(views: [status, fileSize])
        metadata.distribution = .fill
        metadata.alignment = .centerY
        metadata.spacing = 12
        for (title, action, shortcut) in [(L10n.text("common.copyFile"), #selector(copyFile), DesktopShortcut.copy),
                                         (L10n.text("common.open"), #selector(openFile), .accept),
                                         (L10n.text("common.revealInFinder"), #selector(revealFile), nil)] as [(String, Selector, DesktopShortcut?)] {
            let button = Kap2ActionButton(title: title, target: self, action: action)
            button.bezelStyle = .rounded
            button.toolTip = shortcut?.tooltip(title)
            actions.addArrangedSubview(button)
        }
        actions.spacing = 8
        let buttons = NSStackView(views: [back, spacer, actions, cancel, retry])
        buttons.alignment = .centerY
        buttons.spacing = 8
        let footer = Kap2SurfaceStack(views: [metadata, buttons])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 8
        let inset: CGFloat = 12
        footer.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        footer.style(cornerRadius: 16)

        for view in [previewArea, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            previewArea.leadingAnchor.constraint(equalTo: leadingAnchor),
            previewArea.trailingAnchor.constraint(equalTo: trailingAnchor),
            previewArea.topAnchor.constraint(equalTo: topAnchor),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.topAnchor.constraint(equalTo: previewArea.bottomAnchor, constant: Self.previewGap),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: Self.footerHeight),
            metadata.widthAnchor.constraint(equalTo: footer.widthAnchor, constant: -2 * inset),
            buttons.widthAnchor.constraint(equalTo: metadata.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let bounds = previewArea.bounds
        let size = VideoPreview.fittedSize(outputPixels, in: bounds.size, at: window?.backingScaleFactor ?? 1)
        media.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                             width: size.width, height: size.height)
    }

    func preferredWindowSize(in available: CGSize, at backingScale: CGFloat, insets: CGSize) -> CGSize {
        let fixedHeight = Self.footerHeight + Self.previewGap + insets.height
        let heightLimit = min(available.height, floor(available.width / Self.minimumPreferredWindowAspectRatio))
        let limit = CGSize(width: min(Self.preferredPreviewLimit.width, available.width - insets.width),
                           height: min(Self.preferredPreviewLimit.height, heightLimit - fixedHeight))
        let preview = VideoPreview.fittedSize(outputPixels, in: limit, at: backingScale)
        let height = min(heightLimit, max(Self.minimumSize.height + insets.height, ceil(preview.height) + fixedHeight))
        let width = min(available.width, max(Self.minimumSize.width + insets.width, ceil(preview.width) + insets.width,
                                             ceil(height * Self.minimumPreferredWindowAspectRatio)))
        return CGSize(width: width, height: height)
    }

    func begin(format: VideoExport, size: CGSize, filename: String) {
        clearPreview()
        outputPixels = size
        needsLayout = true
        retry.isHidden = true
        cancel.isHidden = false
        cancel.isEnabled = true
        updateStatus(filename)
        updateProgress(L10n.text("export.result.exporting", ["format": format.title]), fraction: nil)
    }

    func fail(_ message: String) {
        clearPreview()
        retry.isHidden = false
        updateStatus(message)
    }

    func updateProgress(_ message: String, fraction: Double?) {
        guard cancel.isEnabled, !cancel.isHidden else { return }
        progressStatus.stringValue = message
        progressPanel.isHidden = false
        if let fraction {
            activity.stopAnimation(nil)
            activity.isHidden = true
            progress.doubleValue = fraction
            progress.isHidden = false
        } else {
            progress.isHidden = true
            activity.isHidden = false
            activity.startAnimation(nil)
        }
    }

    func show(_ url: URL, format: VideoExport, status message: String? = nil) {
        hideProgress()
        cancel.isHidden = true
        self.url = url
        media.isHidden = false
        needsLayout = true
        actions.isHidden = false
        animatedImage = format.isAnimatedImage
        if format.isAnimatedImage {
            image.image = NSImage(contentsOf: url)
            image.animates = true
            image.isHidden = false
        } else {
            let asset = AVURLAsset(url: url)
            previewTask = Task { [weak self] in
                let playable = (try? await asset.load(.isPlayable)) == true
                guard let self, !Task.isCancelled, self.url == url else { return }
                if playable {
                    video.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                    video.isHidden = false
                    if window?.isKeyWindow == true { video.player?.play() }
                } else {
                    image.image = NSImage(systemSymbolName: "film", accessibilityDescription: L10n.text("export.result.video"))
                    image.isHidden = false
                    updateStatus(L10n.text("export.result.useOpen", ["status": status.stringValue]))
                }
            }
        }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        fileSize.stringValue = bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
        fileSize.isHidden = bytes == nil
        updateStatus([message, url.lastPathComponent].compactMap { $0 }.joined(separator: " · "))
    }

    func pause() { video.player?.pause() }

    func handleShortcut(_ event: NSEvent) -> Bool {
        if DesktopShortcut.escape.matches(event) {
            if event.isARepeat { return true }
            if cancel.isHidden { goBack() }
            else if cancel.isEnabled { cancelExport() }
            return true
        }
        let command: (() -> Void)?
        if DesktopShortcut.copy.matches(event), url != nil { command = copyFile }
        else if DesktopShortcut.accept.matches(event), url != nil { command = openFile }
        else if DesktopShortcut.space.matches(event), !(window?.firstResponder is NSControl) {
            if let player = video.player { command = { self.togglePlayback(player) } }
            else if animatedImage, image.image != nil { command = { self.image.animates.toggle() } }
            else { command = nil }
        } else { command = nil }
        guard let command else { return false }
        if !event.isARepeat { command() }
        return true
    }

    private func togglePlayback(_ player: AVPlayer) {
        if player.rate != 0 { player.pause(); return }
        if let duration = player.currentItem?.duration.seconds, duration.isFinite,
           player.currentTime().seconds >= duration - 1.0 / 60_000 {
            player.seek(to: .zero)
        }
        player.play()
    }

    func clearPreview() {
        previewTask?.cancel()
        previewTask = nil
        hideProgress()
        cancel.isHidden = true
        media.isHidden = true
        pause()
        video.player = nil
        video.isHidden = true
        image.image = nil
        image.isHidden = true
        animatedImage = false
        actions.isHidden = true
        fileSize.isHidden = true
        url = nil
        needsLayout = true
    }

    private func hideProgress() {
        activity.stopAnimation(nil)
        progressPanel.isHidden = true
    }

    private func updateStatus(_ message: String) {
        status.stringValue = message
        status.toolTip = message
    }

    @objc private func goBack() { onBack?() }
    @objc private func retryExport() { onRetry?() }

    @objc private func cancelExport() {
        updateProgress(L10n.text("export.result.canceling"), fraction: nil)
        cancel.isEnabled = false
        onCancel?()
    }

    @objc private func copyFile() {
        guard let url else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        updateStatus(pasteboard.writeObjects([url as NSURL]) ? L10n.text("export.result.copied", ["filename": url.lastPathComponent]) : L10n.text("export.result.copyFailed"))
    }

    @objc private func openFile() {
        if let url, !NSWorkspace.shared.open(url) { updateStatus(L10n.text("export.result.openFailed")) }
    }

    @objc private func revealFile() {
        if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
