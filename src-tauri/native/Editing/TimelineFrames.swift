import AVFoundation

@MainActor
final class TimelineFrames {
    private final class Thumbnail {
        let key: Int64
        let image: CGImage
        var halfInterval: Double

        init(key: Int64, image: CGImage, halfInterval: Double) {
            self.key = key
            self.image = image
            self.halfInterval = halfInterval
        }
    }

    private let images = NSCache<NSNumber, Thumbnail>()
    private var cachedKeys: Set<Int64> = []
    // Keep visible pixels alive even if NSCache evicts their entries during a redraw.
    private var displayed: [Int64: Thumbnail] = [:]
    private var generator: AVAssetImageGenerator?
    private var requestTask: Task<Void, Never>?
    private var batch = UUID()
    private var requested: [Int64: Double] = [:]
    private var inFlight: Set<Int64> = []
    private var failed: Set<Int64> = []
    var onFrame: (() -> Void)?

    init() {
        images.totalCostLimit = 16 * 1024 * 1024
        images.countLimit = 180
    }

    func setAsset(_ asset: AVAsset?) {
        requestTask?.cancel()
        requestTask = nil
        batch = UUID()
        generator?.cancelAllCGImageGeneration()
        generator = asset.map { asset in
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 192, height: 108)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 5)
            generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
            return generator
        }
        requested.removeAll()
        inFlight.removeAll()
        failed.removeAll()
        images.removeAllObjects()
        cachedKeys.removeAll()
        displayed.removeAll()
    }

    func image(at time: Double) -> CGImage? {
        guard let key = Self.key(time) else { return nil }
        return displayed[key]?.image
    }

    func requestVisible(_ tiles: [TimelineProjection.Tile]) {
        guard generator != nil else { return }
        var next: [Int64: Double] = [:]
        for tile in tiles {
            guard let key = Self.key(tile.time) else { continue }
            next[key] = max(next[key] ?? 0, tile.halfInterval)
        }
        guard next != requested else { return }
        updateDisplayedFrames(for: next)
        requested = next
        failed.formIntersection(next.keys)
        requestTask?.cancel()
        requestTask = Task { [weak self] in
            // On resize and rapid pan, wait for a viewport before starting more reads.
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else { return }
            self?.requestFrames()
        }
    }

    private func updateDisplayedFrames(for next: [Int64: Double]) {
        var ready: [Int64: Thumbnail] = [:]
        for key in cachedKeys { ready[key] = images.object(forKey: NSNumber(value: key)) }
        cachedKeys = Set(ready.keys)
        for frame in displayed.values { ready[frame.key] = frame }

        displayed = next.reduce(into: [:]) { visible, sample in
            let (key, halfInterval) = sample
            if let exact = ready[key] {
                exact.halfInterval = max(exact.halfInterval, halfInterval)
                visible[key] = exact
            } else {
                visible[key] = nearestFrame(to: key, halfInterval: halfInterval, among: ready.values)
            }
        }
    }

    private func nearestFrame(to key: Int64, halfInterval: Double,
                              among frames: Dictionary<Int64, Thumbnail>.Values) -> Thumbnail? {
        var nearest: Thumbnail?
        var nearestDistance = Double.infinity
        for frame in frames {
            let distance = abs(Double(frame.key) - Double(key)) / Double(Self.timescale)
            // One tick covers rounding when both sample times are quantized to cache keys.
            guard distance <= max(frame.halfInterval, halfInterval) + 1 / Double(Self.timescale) else { continue }
            if distance < nearestDistance || (distance == nearestDistance && frame.key < (nearest?.key ?? .max)) {
                nearest = frame
                nearestDistance = distance
            }
        }
        return nearest
    }

    private func requestFrames() {
        guard let generator else { return }
        if !inFlight.isSubset(of: requested.keys) {
            batch = UUID()
            generator.cancelAllCGImageGeneration()
            inFlight.removeAll()
        }
        let missing = requested.keys.filter { key in
            displayed[key]?.key != key && !inFlight.contains(key) && !failed.contains(key)
        }
        guard !missing.isEmpty else { return }
        inFlight.formUnion(missing)
        let generation = batch
        let times = missing.sorted().map { NSValue(time: CMTime(value: $0, timescale: Self.timescale)) }
        generator.generateCGImagesAsynchronously(forTimes: times) { [weak self] time, image, _, _, _ in
            guard let key = Self.key(time.seconds) else { return }
            Task { @MainActor [weak self] in
                guard let self, batch == generation else { return }
                inFlight.remove(key)
                guard let halfInterval = requested[key] else { return }
                if let image {
                    let frame = Thumbnail(key: key, image: image, halfInterval: halfInterval)
                    images.setObject(frame, forKey: NSNumber(value: key), cost: image.bytesPerRow * image.height)
                    cachedKeys.insert(key)
                    displayed[key] = frame
                    onFrame?()
                } else {
                    failed.insert(key)
                }
            }
        }
    }

    private nonisolated static let timescale: CMTimeScale = 60_000

    private nonisolated static func key(_ seconds: Double) -> Int64? {
        Int64(exactly: (seconds * Double(timescale)).rounded())
    }
}
