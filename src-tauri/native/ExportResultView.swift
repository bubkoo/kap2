import AppKit
import AVKit

@MainActor
final class ExportResultView: NSView {
    private static let footerHeight: CGFloat = 72
    private static let previewGap: CGFloat = 12
    static let minimumSize = CGSize(width: 448, height: 88 + footerHeight + previewGap)

    private let previewArea = NSView()
    private let media = NSView()
    private let video = AVPlayerView()
    private let image = NSImageView()
    private let progress = NSProgressIndicator()
    private let status = NSTextField(labelWithString: "")
    private let fileSize = NSTextField(labelWithString: "")
    private let actions = NSStackView()
    private let cancel = NSButton()
    private let retry = NSButton()
    private var url: URL?
    private var previewTask: Task<Void, Never>?
    private var outputPixels = CGSize.zero

    var onBack: (() -> Void)?
    var onCancel: (() -> Void)?
    var onRetry: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let back = NSButton(title: L10n.text("export.backToEditing"), target: self, action: #selector(goBack))
        back.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
        back.imagePosition = .imageLeading
        back.bezelStyle = .rounded
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        cancel.title = L10n.text("export.cancel")
        cancel.target = self
        cancel.action = #selector(cancelExport)
        retry.title = L10n.text("common.retry")
        retry.target = self
        retry.action = #selector(retryExport)
        previewArea.addSubview(media)
        media.wantsLayer = true
        media.layer?.backgroundColor = NSColor.black.cgColor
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
        progress.style = .spinning
        progress.isDisplayedWhenStopped = false
        progress.controlSize = .regular
        progress.appearance = NSAppearance(named: .darkAqua)
        progress.translatesAutoresizingMaskIntoConstraints = false
        media.addSubview(progress)
        NSLayoutConstraint.activate([
            progress.centerXAnchor.constraint(equalTo: media.centerXAnchor),
            progress.centerYAnchor.constraint(equalTo: media.centerYAnchor)
        ])

        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fileSize.textColor = .secondaryLabelColor
        fileSize.setContentHuggingPriority(.required, for: .horizontal)
        fileSize.setContentCompressionResistancePriority(.required, for: .horizontal)
        let metadata = NSStackView(views: [status, fileSize])
        metadata.alignment = .centerY
        metadata.spacing = 12
        for (title, action) in [(L10n.text("common.copyFile"), #selector(copyFile)), (L10n.text("common.open"), #selector(openFile)),
                                (L10n.text("common.revealInFinder"), #selector(revealFile))] {
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .rounded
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
        let fitted = VideoPreview.fittedSize(outputPixels, in: bounds.size, at: window?.backingScaleFactor ?? 1)
        let size = url == nil ? CGSize(width: max(min(88, bounds.width), fitted.width),
                                      height: max(min(64, bounds.height), fitted.height)) : fitted
        media.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                             width: size.width, height: size.height)
    }

    func preferredSize(in available: CGSize, at backingScale: CGFloat) -> CGSize {
        let footer = Self.footerHeight + Self.previewGap
        let limit = CGSize(width: available.width, height: available.height - footer)
        let preview = VideoPreview.fittedSize(outputPixels, in: limit, at: backingScale)
        return CGSize(width: min(available.width, max(Self.minimumSize.width, ceil(preview.width))),
                      height: min(available.height, max(Self.minimumSize.height, ceil(preview.height) + footer)))
    }

    func begin(format: VideoExport, size: CGSize) {
        clearPreview()
        outputPixels = size
        needsLayout = true
        retry.isHidden = true
        cancel.isHidden = false
        cancel.isEnabled = true
        updateStatus(L10n.text("export.result.exporting", ["format": format.title]))
        progress.startAnimation(nil)
    }

    func fail(_ message: String) {
        clearPreview()
        progress.stopAnimation(nil)
        cancel.isHidden = true
        retry.isHidden = false
        updateStatus(message)
    }

    func updateProgress(_ message: String, _ fraction: Double?) {
        guard cancel.isEnabled, !cancel.isHidden else { return }
        updateStatus(fraction.map { message + " · " + $0.formatted(.percent.precision(.fractionLength(0))) } ?? message)
    }

    func show(_ url: URL, format: VideoExport, status message: String? = nil) {
        progress.stopAnimation(nil)
        cancel.isHidden = true
        self.url = url
        needsLayout = true
        actions.isHidden = false
        if format.isAnimatedImage {
            image.image = NSImage(contentsOf: url)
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

    func handleEscape() -> Bool {
        guard !isHidden else { return false }
        if cancel.isHidden { goBack() }
        else if cancel.isEnabled { cancelExport() }
        return true
    }

    func clearPreview() {
        previewTask?.cancel()
        previewTask = nil
        progress.stopAnimation(nil)
        pause()
        video.player = nil
        video.isHidden = true
        image.image = nil
        image.isHidden = true
        actions.isHidden = true
        fileSize.isHidden = true
        url = nil
        needsLayout = true
    }

    private func updateStatus(_ message: String) {
        status.stringValue = message
        status.toolTip = message
    }

    @objc private func goBack() { onBack?() }
    @objc private func retryExport() { onRetry?() }

    @objc private func cancelExport() {
        cancel.isEnabled = false
        updateStatus(L10n.text("export.result.canceling"))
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
