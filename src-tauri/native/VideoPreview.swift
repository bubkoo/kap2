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
        let frame: CGRect
        if sourceSize.width > 0, sourceSize.height > 0 {
            let backingScale = window?.backingScaleFactor ?? 1
            let scale = min(1 / backingScale, bounds.width / sourceSize.width, bounds.height / sourceSize.height)
            let size = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
            frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                           width: size.width, height: size.height)
        } else {
            frame = .zero
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = frame
        CATransaction.commit()
    }
}
