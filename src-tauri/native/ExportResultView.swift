import AppKit
import AVKit

@MainActor
final class ExportResultView: NSView {
    private let video = AVPlayerView()
    private let image = NSImageView()
    private let progress = NSProgressIndicator()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let actions = NSStackView()
    private let cancel = NSButton()
    private let retry = NSButton()
    private var url: URL?
    private var previewTask: Task<Void, Never>?

    var onBack: (() -> Void)?
    var onCancel: (() -> Void)?
    var onRetry: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let back = NSButton(title: "Back to Editing", target: self, action: #selector(goBack))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        cancel.title = "Cancel Export"
        cancel.target = self
        cancel.action = #selector(cancelExport)
        retry.title = "Retry…"
        retry.target = self
        retry.action = #selector(retryExport)
        let header = NSStackView(views: [back, spacer, cancel, retry])
        header.alignment = .centerY
        header.setHuggingPriority(.defaultHigh, for: .vertical)

        let media = NSView()
        media.wantsLayer = true
        media.layer?.backgroundColor = NSColor.black.cgColor
        media.layer?.cornerRadius = 20
        media.layer?.masksToBounds = true
        video.controlsStyle = .inline
        video.videoGravity = .resizeAspect
        image.imageScaling = .scaleProportionallyUpOrDown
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

        status.maximumNumberOfLines = 3
        status.lineBreakMode = .byTruncatingMiddle
        actions.addArrangedSubview(NSButton(title: "Copy File", target: self, action: #selector(copyFile)))
        actions.addArrangedSubview(NSButton(title: "Open", target: self, action: #selector(openFile)))
        actions.addArrangedSubview(NSButton(title: "Show in Finder", target: self, action: #selector(revealFile)))
        actions.spacing = 8
        let footer = Kap2SurfaceStack(views: [status, actions])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 8
        let inset: CGFloat = 14
        footer.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        footer.style(cornerRadius: 18)
        footer.setHuggingPriority(.defaultHigh, for: .vertical)

        let content = NSStackView(views: [header, media, footer])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            media.heightAnchor.constraint(greaterThanOrEqualToConstant: 180),
            status.widthAnchor.constraint(equalTo: footer.widthAnchor, constant: -2 * inset)
        ] + [header, media, footer].map { $0.widthAnchor.constraint(equalTo: content.widthAnchor) })
    }

    required init?(coder: NSCoder) { nil }

    func begin(format: VideoExport) {
        clearPreview()
        retry.isHidden = true
        cancel.isHidden = false
        cancel.isEnabled = true
        status.stringValue = "Exporting \(format.title)…"
        progress.startAnimation(nil)
    }

    func fail(_ message: String) {
        clearPreview()
        progress.stopAnimation(nil)
        cancel.isHidden = true
        retry.isHidden = false
        status.stringValue = message
    }

    func updateProgress(_ message: String, _ fraction: Double?) {
        guard cancel.isEnabled, !cancel.isHidden else { return }
        status.stringValue = fraction.map { message + " · " + $0.formatted(.percent.precision(.fractionLength(0))) } ?? message
    }

    func show(_ url: URL, format: VideoExport, status message: String? = nil) {
        progress.stopAnimation(nil)
        cancel.isHidden = true
        self.url = url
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
                    image.image = NSImage(systemSymbolName: "film", accessibilityDescription: "Exported Video")
                    image.isHidden = false
                    status.stringValue += " · Use Open to play this format."
                }
            }
        }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        let size = bytes.map { " · " + ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
        status.stringValue = [message, url.lastPathComponent + size].compactMap { $0 }.joined(separator: " · ")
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
        url = nil
    }

    @objc private func goBack() { onBack?() }
    @objc private func retryExport() { onRetry?() }

    @objc private func cancelExport() {
        cancel.isEnabled = false
        status.stringValue = "Canceling export…"
        onCancel?()
    }

    @objc private func copyFile() {
        guard let url else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        status.stringValue = pasteboard.writeObjects([url as NSURL]) ? "Copied \(url.lastPathComponent)" : "Could not copy the file"
    }

    @objc private func openFile() {
        if let url, !NSWorkspace.shared.open(url) { status.stringValue = "Could not open the exported file" }
    }

    @objc private func revealFile() {
        if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
