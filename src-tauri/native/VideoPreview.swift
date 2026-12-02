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

@MainActor
final class VideoPreview: NSView {
    let playerLayer = AVPlayerLayer()
    var sourceSize = CGSize.zero {
        didSet { needsLayout = true }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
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
        playerLayer.frame = frame
        CATransaction.commit()
    }

    static func fittedSize(_ pixels: CGSize, in available: CGSize, at backingScale: CGFloat) -> CGSize {
        guard pixels.width > 0, pixels.height > 0, available.width > 0, available.height > 0 else { return .zero }
        let scale = min(1 / backingScale, available.width / pixels.width, available.height / pixels.height)
        return CGSize(width: pixels.width * scale, height: pixels.height * scale)
    }
}
