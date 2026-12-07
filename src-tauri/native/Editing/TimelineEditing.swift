import Foundation

enum TimelineHandle: CaseIterable {
    case playhead, start, end
}

struct TimelineSelection: Equatable {
    let duration: Double
    let frameDuration: Double
    private(set) var start: Double
    private(set) var end: Double
    private(set) var position: Double
    var trimRange: ClosedRange<Double> { start...end }

    init(duration: Double = 0, frameDuration: Double = 1.0 / 30, start: Double = 0, end: Double? = nil) {
        let length = duration.isFinite ? max(0, duration) : 0
        self.duration = length
        self.frameDuration = frameDuration.isFinite && frameDuration > 0 ? frameDuration : 1.0 / 30
        let minimum = min(length, self.frameDuration)
        let lower = start.isFinite ? min(max(0, start), length) : 0
        let proposedEnd = end.flatMap { $0.isFinite ? min($0, length) : nil } ?? length
        if proposedEnd > lower {
            // Existing edits may have sub-frame endpoints. Keep them until a handle is moved.
            self.start = lower
            self.end = proposedEnd
        } else {
            self.start = min(lower, max(0, self.duration - minimum))
            self.end = self.start + minimum
        }
        self.position = self.start
    }

    static func sourceFrameDuration(estimatedRate: Double, savedRate: Int?, minimumDuration: Double) -> Double {
        let measured = estimatedRate.isFinite && estimatedRate > 0 ? estimatedRate : 0
        if let savedRate, savedRate > 0, measured == 0 || abs(measured - Double(savedRate)) > 0.5 {
            // A sparse recording's average sample rate can be far below its capture rate.
            return 1 / Double(savedRate)
        }
        if measured > 0 { return 1 / measured }
        if minimumDuration.isFinite, minimumDuration > 0 { return minimumDuration }
        return 1.0 / 30
    }

    func value(for handle: TimelineHandle) -> Double {
        switch handle {
        case .playhead: position
        case .start: start
        case .end: end
        }
    }

    func limits(for handle: TimelineHandle) -> ClosedRange<Double> {
        let minimum = min(frameDuration, end - start)
        switch handle {
        case .playhead: return 0...duration
        case .start: return 0...max(0, end - minimum)
        case .end: return min(duration, start + minimum)...duration
        }
    }

    mutating func updatePlayback(_ time: Double) {
        guard time.isFinite else { return }
        position = min(max(0, time), duration)
    }

    mutating func set(_ handle: TimelineHandle, to time: Double) {
        guard duration > 0, time.isFinite else { return }
        let bounds = limits(for: handle)
        let next = min(max(bounds.lowerBound, snappedTime(time)), bounds.upperBound)
        switch handle {
        case .playhead: position = next
        case .start: start = next
        case .end: end = next
        }
    }

    mutating func step(_ handle: TimelineHandle, direction: Double) {
        set(handle, to: value(for: handle) + direction * frameDuration)
    }

    func trimmingAtPlayhead(_ handle: TimelineHandle) -> Self? {
        guard handle != .playhead, position > start, position < end else { return nil }
        let boundary = snappedTime(position)
        let tolerance = 4 * max(start.ulp, end.ulp)
        guard min(boundary - start, end - boundary) >= frameDuration - tolerance else { return nil }
        var trimmed = self
        trimmed.set(handle, to: boundary)
        return trimmed
    }

    mutating func restoreTrim(_ range: ClosedRange<Double>) {
        guard range.lowerBound >= 0, range.upperBound <= duration, range.lowerBound < range.upperBound else { return }
        start = range.lowerBound
        end = range.upperBound
    }

    mutating func returnPlayheadToTrimStartIfOutside() {
        if !trimRange.contains(position) { position = start }
    }

    mutating func translate(by offset: Double) {
        guard offset.isFinite, duration > 0 else { return }
        let width = end - start
        let next = min(max(0, snappedTime(start + offset)), duration - width)
        start = next
        end = next + width
    }

    private func snappedTime(_ time: Double) -> Double {
        if time <= 0 { return 0 }
        if time >= duration { return duration }
        return (time / frameDuration).rounded() * frameDuration
    }
}

struct TimelineProjection: Equatable {
    struct Tile {
        let time: Double
        let halfInterval: Double
        let x: CGFloat
        let width: CGFloat
    }

    let duration: Double
    private(set) var width: CGFloat = 0
    private(set) var zoom: CGFloat = 1
    private(set) var offset: CGFloat = 0

    static let inset: CGFloat = 12
    static let maximumZoom: CGFloat = 64

    init(duration: Double) {
        self.duration = duration
    }

    var visibleWidth: CGFloat { max(1, width - 2 * Self.inset) }
    var contentWidth: CGFloat { visibleWidth * zoom }
    var maximumOffset: CGFloat { contentWidth - visibleWidth }
    var pointsPerSecond: CGFloat { duration > 0 ? contentWidth / duration : 0 }

    func x(for time: Double) -> CGFloat { Self.inset + time * pointsPerSecond - offset }

    func time(at x: CGFloat) -> Double {
        guard duration > 0 else { return 0 }
        return min(duration, max(0, (x - Self.inset + offset) / pointsPerSecond))
    }

    mutating func resize(to width: CGFloat) {
        let center = time(at: self.width / 2)
        self.width = max(0, width)
        scroll(to: center * pointsPerSecond - visibleWidth / 2)
    }

    mutating func setZoom(_ scale: CGFloat, anchoredAt x: CGFloat) {
        guard scale.isFinite, x.isFinite else { return }
        let anchor = min(max(x, Self.inset), Self.inset + visibleWidth)
        let time = time(at: anchor)
        zoom = min(max(scale, 1), Self.maximumZoom)
        scroll(to: Self.inset + time * pointsPerSecond - anchor)
    }

    mutating func scroll(to position: CGFloat) {
        guard position.isFinite else { return }
        offset = min(max(0, position), maximumOffset)
    }

    mutating func follow(_ time: Double) {
        guard maximumOffset > 0 else { return }
        let localX = x(for: time) - Self.inset
        if localX < 0 || localX > visibleWidth - min(38, visibleWidth * 0.14) {
            scroll(to: time * pointsPerSecond - visibleWidth * 0.17)
        }
    }

    // Allow some overlap between the old and new viewport so a short pan keeps cached frames.
    func visibleTiles(idealWidth: CGFloat = 65) -> [Tile] {
        guard duration > 0, width > 2 * Self.inset else { return [] }
        let count = max(1, Int(ceil(contentWidth / idealWidth)))
        let tileWidth = contentWidth / CGFloat(count)
        let interval = duration / Double(count)
        let first = max(0, Int(floor(offset / tileWidth)) - 1)
        let last = min(count, Int(ceil((offset + visibleWidth) / tileWidth)) + 1)
        return (first..<last).map { index in
            Tile(time: (Double(index) + 0.5) * interval, halfInterval: interval / 2,
                 x: Self.inset + CGFloat(index) * tileWidth - offset, width: tileWidth)
        }
    }

    func majorTickInterval(frameDuration: Double, pixels: CGFloat = 90) -> Double {
        guard pointsPerSecond > 0 else { return 1 }
        let desired = Double(pixels / pointsPerSecond)
        if desired < 1, frameDuration > 0, frameDuration < 1 {
            for frames in [1.0, 2, 5, 10] {
                let step = frames * frameDuration
                if step >= desired { return min(1, step) }
            }
            return 1
        }
        let scale = pow(10.0, floor(log10(max(1, desired))))
        return [1.0, 2, 5, 10].map { $0 * scale }.first { $0 >= desired } ?? 10 * scale
    }
}
