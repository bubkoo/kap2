import AppKit
import AVFoundation

/// Pixel coordinates in the displayed orientation, with the origin at the top left.
struct VideoGeometry {
    let size: CGSize
    let transform: CGAffineTransform

    static func load(_ track: AVAssetTrack) async throws -> VideoGeometry {
        let original = try await track.load(.naturalSize)
        let orientation = try await track.load(.preferredTransform)
        let extent = CGRect(origin: .zero, size: original).applying(orientation).standardized
        return VideoGeometry(size: extent.size, transform: orientation.concatenating(
            CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        ))
    }
}

extension AVPlayer {
    @MainActor
    func togglePreviewPlayback() {
        if rate != 0 {
            pause()
            return
        }
        if let duration = currentItem?.duration.seconds, duration.isFinite,
           currentTime().seconds >= duration - 1.0 / 60_000 {
            seek(to: .zero)
        }
        play()
    }
}

@MainActor
final class PreviewMediaFrame: NSView {
    private let outline = CALayer()

    init(cornerRadius: CGFloat = 5) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        outline.cornerRadius = cornerRadius
        outline.zPosition = 1
        layer?.addSublayer(outline)
        updateOutline()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateOutline()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateOutline()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.frame = bounds
        CATransaction.commit()
    }

    private func updateOutline() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            outline.borderColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
        }
        outline.borderWidth = 1 / (window?.backingScaleFactor ?? 1)
    }
}

@MainActor
final class VideoPreview: NSView {
    let playerLayer = AVPlayerLayer()
    private let media = NSView(frame: .zero)
    var sourceSize = CGSize.zero {
        didSet { needsLayout = true }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
        media.wantsLayer = true
        addSubview(media)
        media.layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = Self.fittedSize(sourceSize, in: bounds.size, at: window?.backingScaleFactor ?? 1)
        let frame = size == .zero ? .zero : CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                                  width: size.width, height: size.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        media.frame = frame
        playerLayer.frame = media.bounds
        CATransaction.commit()
    }

    static func fittedSize(_ pixels: CGSize, in available: CGSize, at backingScale: CGFloat) -> CGSize {
        guard pixels.width > 0, pixels.height > 0, available.width > 0, available.height > 0 else { return .zero }
        let scale = min(1 / backingScale, available.width / pixels.width, available.height / pixels.height)
        return CGSize(width: pixels.width * scale, height: pixels.height * scale)
    }
}
