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
final class CropPreview: NSView {
    let playerLayer = AVPlayerLayer()
    private let outline = CropOverlay()

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = 20
        layer?.masksToBounds = true
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
        addSubview(outline)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
        outline.frame = bounds
    }

    var onChange: ((CGRect?) -> Void)? {
        get { outline.onChange }
        set { outline.onChange = newValue }
    }

    func setVideoSize(_ size: CGSize) { outline.setVideoSize(size) }
    func resetCrop() { outline.resetCrop() }
    func restoreCrop(_ crop: CGRect?) { outline.restoreCrop(crop) }
}

private final class CropOverlay: NSView {
    private var imageSize = CGSize.zero
    private var crop = CGRect.zero
    private var drag: Drag?
    var onChange: ((CGRect?) -> Void)?

    private struct Drag {
        let start: CGPoint
        let crop: CGRect
        let corner: CGPoint?
    }

    override var isFlipped: Bool { true }

    func setVideoSize(_ size: CGSize) {
        imageSize = size
        resetCrop()
    }

    func resetCrop() {
        drag = nil
        crop = CGRect(origin: .zero, size: imageSize)
        onChange?(nil)
        needsDisplay = true
    }

    func restoreCrop(_ proposed: CGRect?) {
        guard let proposed,
              [proposed.minX, proposed.minY, proposed.width, proposed.height].allSatisfy({ $0.isFinite }) else {
            resetCrop()
            return
        }
        let full = CGRect(x: 0, y: 0, width: floor(imageSize.width / 2) * 2, height: floor(imageSize.height / 2) * 2)
        let selection = proposed.standardized.intersection(full)
        guard !selection.isNull, selection.width >= min(16, full.width),
              selection.height >= min(16, full.height), !full.isEmpty else {
            resetCrop()
            return
        }
        crop = CGRect(x: floor(selection.minX / 2) * 2, y: floor(selection.minY / 2) * 2,
                      width: floor(selection.width / 2) * 2, height: floor(selection.height / 2) * 2)
        onChange?(crop == CGRect(origin: .zero, size: imageSize) ? nil : crop)
        needsDisplay = true
    }

    private var videoRect: CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        return AVMakeRect(aspectRatio: imageSize, insideRect: bounds)
    }

    private var selectionRect: CGRect {
        let frame = videoRect
        guard !frame.isEmpty else { return .zero }
        let scale = frame.width / imageSize.width
        return CGRect(x: frame.minX + crop.minX * scale, y: frame.minY + crop.minY * scale,
                      width: crop.width * scale, height: crop.height * scale)
    }

    private var corners: [CGPoint] {
        [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)]
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let selected = selectionRect
        guard imageSize.width >= 2, imageSize.height >= 2, !selected.isEmpty else { return }
        let corner = corners.first {
            abs(point.x - (selected.minX + $0.x * selected.width)) <= 12 &&
            abs(point.y - (selected.minY + $0.y * selected.height)) <= 12
        }
        guard corner != nil || selected.contains(point) else { return }
        drag = Drag(start: point, crop: crop, corner: corner)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag, videoRect.width > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        let scale = imageSize.width / videoRect.width
        let dx = ((point.x - drag.start.x) * scale / 2).rounded() * 2
        let dy = ((point.y - drag.start.y) * scale / 2).rounded() * 2
        let width = floor(imageSize.width / 2) * 2
        let height = floor(imageSize.height / 2) * 2
        let original = drag.crop.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        let minWidth = min(16, width)
        let minHeight = min(16, height)
        if let corner = drag.corner {
            let minX = corner.x == 0 ? clamp(original.minX + dx, 0, original.maxX - minWidth) : original.minX
            let minY = corner.y == 0 ? clamp(original.minY + dy, 0, original.maxY - minHeight) : original.minY
            let maxX = corner.x == 1 ? clamp(original.maxX + dx, minX + minWidth, width) : original.maxX
            let maxY = corner.y == 1 ? clamp(original.maxY + dy, minY + minHeight, height) : original.maxY
            crop = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        } else {
            crop.origin.x = clamp(original.minX + dx, 0, width - original.width)
            crop.origin.y = clamp(original.minY + dy, 0, height - original.height)
        }
        onChange?(crop == CGRect(origin: .zero, size: imageSize) ? nil : crop)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) { drag = nil }

    override func draw(_ dirtyRect: NSRect) {
        let selected = selectionRect
        guard !selected.isEmpty else { return }
        let shade = NSBezierPath(rect: videoRect)
        shade.appendRect(selected)
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.62).setFill()
        shade.fill()

        let tint = NSColor(calibratedRed: 0.87, green: 0.81, blue: 1, alpha: 1)
        tint.setStroke()
        let border = NSBezierPath(rect: selected.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1.5
        border.stroke()
        tint.setFill()
        for corner in corners {
            let x = selected.minX + selected.width * corner.x
            let y = selected.minY + selected.height * corner.y
            NSBezierPath(ovalIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10)).fill()
        }
    }

    private func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        max(lower, min(value, upper))
    }
}
