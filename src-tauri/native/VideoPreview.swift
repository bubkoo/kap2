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

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = 20
        layer?.masksToBounds = true
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}
