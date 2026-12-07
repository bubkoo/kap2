import Foundation

enum VideoTimecode {
    static let defaultFrameRate = 30

    static func nominalRate(_ framesPerSecond: Double) -> Int {
        guard framesPerSecond.isFinite, framesPerSecond > 0,
              let rate = Int(exactly: framesPerSecond.rounded()) else { return defaultFrameRate }
        return max(1, rate)
    }

    static func format(_ seconds: Double, frameRate: Int = defaultFrameRate) -> String {
        let rate = Int64(frameRate > 0 ? frameRate : defaultFrameRate)
        let elapsed = seconds.isFinite ? max(0, seconds) : 0
        // Correct a rounding error at exact frame boundaries.
        let frames = Int64(exactly: (elapsed * Double(rate)).nextUp.rounded(.down)) ?? 0
        let wholeSeconds = frames / rate
        let frameDigits = Int32(max(2, String(rate - 1).count))
        return String(format: "%lld:%02lld:%0*lld", wholeSeconds / 60, wholeSeconds % 60, frameDigits, frames % rate)
    }
}
