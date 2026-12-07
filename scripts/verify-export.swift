import AVFoundation
import Foundation
import ImageIO

@main
struct VerifyExport {
    @MainActor
    static func main() async throws {
        let directory = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        let source = directory.appending(path: "fixture.mp4")
        if CommandLine.arguments.contains("--av1-fallback") {
            var updates: [VideoExport.ProgressUpdate] = []
            try await VideoExport.av1.write(source: source, destination: directory.appending(path: "av1-fallback.mp4"),
                range: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)),
                size: ExportSize(width: 128, height: 72), fps: 12) { updates.append($0) }
            verifyProgress(updates)
            print("PASS AV1 export reported progress and skipped FFmpeg without an AV1 encoder")
            return
        }
        if CommandLine.arguments.contains("--ffmpeg-launch-fallback") {
            let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
            let size = ExportSize(width: 128, height: 72)
            var updates: [VideoExport.ProgressUpdate] = []
            try await VideoExport.webm.write(source: source, destination: directory.appending(path: "fallback.webm"),
                                             range: range, size: size, fps: 12) { updates.append($0) }
            verifyProgress(updates)
            try await VideoExport.apng.write(source: source, destination: directory.appending(path: "fallback.apng"),
                                             range: range, size: size, fps: 12, loops: false)
            print("PASS WebM and APNG export used the next FFmpeg after a launch failure")
            return
        }
        if CommandLine.arguments.contains("--multi-audio") {
            let source = directory.appending(path: "multi-audio.mp4")
            let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
            let size = ExportSize(width: 128, height: 72)
            for format: VideoExport in [.av1, .webm] {
                let name = "multi-audio-" + format.rawValue
                for mute in [false, true] {
                    let file = name + (mute ? "-muted" : "")
                    let output = directory.appending(path: file).appendingPathExtension(format.fileExtension)
                    try await format.write(source: source, destination: output, range: range,
                                           muteAudio: mute, size: size, fps: 12)
                }
            }
            return
        }
        let cropped = directory.appending(path: "cropped.mp4")
        var mp4Progress: [VideoExport.ProgressUpdate] = []
        try await VideoExport.mp4.write(source: source, destination: cropped,
            range: CMTimeRange(start: CMTime(value: 2, timescale: 1), duration: CMTime(value: 3, timescale: 1)),
            crop: CGRect(x: 240, y: 120, width: 480, height: 270)) { update in
                precondition(!FileManager.default.fileExists(atPath: cropped.path))
                mp4Progress.append(update)
            }
        verifyProgress(mp4Progress)

        try await verifyShortGIF(source: source, destination: directory.appending(path: "short.gif"), start: 1)
        let longGOP = directory.appending(path: "long-gop.mp4")
        try await verifyShortGIF(source: longGOP, destination: directory.appending(path: "late.gif"), start: 11)
        try await verifyLongGIF(source: longGOP, destination: directory.appending(path: "long.gif"))

        let destination = directory.appending(path: "existing.webm")
        let previous = Data("Existing export".utf8)
        try previous.write(to: destination)

        let duration = try await AVURLAsset(url: source).load(.duration)
        let conversion = Task {
            try await VideoExport.webm.write(source: source, destination: destination,
                range: CMTimeRange(start: .zero, duration: duration))
        }
        let files = FileManager.default
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !(try files.contentsOfDirectory(atPath: directory.path)).contains(where: { $0.hasPrefix(".Kap2-export-") }) {
            if ContinuousClock.now >= deadline {
                conversion.cancel()
                fatalError("The conversion did not start")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        conversion.cancel()
        do {
            _ = try await conversion.value
            fatalError("A canceled conversion completed")
        } catch is CancellationError {}

        let remaining = try files.contentsOfDirectory(atPath: directory.path)
        let result = try Data(contentsOf: destination)
        precondition(result == previous)
        precondition(remaining.allSatisfy { !$0.hasPrefix(".Kap2-export-") })
        print("PASS export cancellation preserved the destination and removed staging files")

        let exclusive = directory.appending(path: "existing.mp4")
        try previous.write(to: exclusive)
        let firstSecond = CMTimeRange(start: .zero, duration: min(duration, CMTime(value: 1, timescale: 1)))
        do {
            try await VideoExport.mp4.write(source: source, destination: exclusive, range: firstSecond,
                                            collisions: .fail)
            fatalError("An exclusive export replaced an existing file")
        } catch let error as POSIXError where error.code == .EEXIST {}
        let retained = try Data(contentsOf: exclusive)
        precondition(retained == previous)
        print("PASS exclusive export preserved the existing destination")

        async let first = VideoExport.mp4.write(source: source, destination: exclusive, range: firstSecond, collisions: .number)
        async let second = VideoExport.mp4.write(source: source, destination: exclusive, range: firstSecond, collisions: .number)
        let numbered = try await [first, second]
        precondition(Set(numbered.map(\.lastPathComponent)) == ["existing 2.mp4", "existing 3.mp4"])
        for url in numbered {
            let seconds = try await AVURLAsset(url: url).load(.duration).seconds
            precondition(abs(seconds - firstSecond.duration.seconds) < 0.1)
        }
        let original = try Data(contentsOf: exclusive)
        precondition(original == previous)
        print("PASS concurrent quick saves published distinct numbered MP4 files and preserved the original")
    }

    @MainActor
    static func verifyShortGIF(source: URL, destination: URL, start: Int64) async throws {
        let range = CMTimeRange(start: CMTime(value: start, timescale: 1), duration: CMTime(value: 5, timescale: 2))
        let settings = GIFSettings(fps: 30, outputSize: ExportSize(width: 128, height: 72), loops: false)
        let input = VideoExport.GIFInput(source: source, range: range, settings: settings)
        let timedOut = try await VideoExport.prepareShortGIF(input, budget: .zero)
        precondition(timedOut == nil, "A timed-out trial returned a size")
        guard let prepared = try await VideoExport.prepareShortGIF(input) else { fatalError("The short GIF trial did not finish") }
        var updates: [VideoExport.ProgressUpdate] = []
        try await VideoExport.gif.write(source: source, destination: destination, range: range, gifSettings: settings) {
            updates.append($0)
        }
        verifyProgress(updates, needsIntermediateUpdate: true)
        let actual = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        precondition(prepared.byteCount == Int64(actual), "The prepared GIF was \(prepared.byteCount) bytes, exported \(actual) bytes")
        guard let gif = CGImageSourceCreateWithURL(destination as CFURL, nil) else { fatalError("Could not open GIF") }
        precondition(CGImageSourceGetCount(gif) == 75, "The 2.5-second GIF dropped frames")

        updates.removeAll()
        let reused = try await VideoExport.gif.write(source: source, destination: destination, range: range,
                                                     gifSettings: settings, collisions: .number, preparedGIF: prepared) {
            updates.append($0)
        }
        precondition(updates == [.finishing] && reused != destination, "The completed trial was encoded again or overwritten")
        let reusedData = try Data(contentsOf: reused)
        let exportedData = try Data(contentsOf: destination)
        precondition(reusedData == exportedData, "The published trial differed from a normal export")

        updates.removeAll()
        try await VideoExport.gif.write(source: source, destination: reused, range: range, gifSettings: settings,
                                        fps: 12, preparedGIF: prepared) { updates.append($0) }
        verifyProgress(updates)
        guard let changed = CGImageSourceCreateWithURL(reused as CFURL, nil) else { fatalError("Could not decode the updated GIF") }
        precondition(CGImageSourceGetCount(changed) == 30, "A different frame rate reused the old trial")
        print("PASS GIF at \(start)s measured all 75 frames (\(actual) bytes), published the trial, and re-encoded after an FPS change")
    }

    static func verifyProgress(_ updates: [VideoExport.ProgressUpdate], needsIntermediateUpdate: Bool = false) {
        precondition(updates.first == .encoding(0) && updates.last == .finishing)
        var previous = -1.0
        for update in updates.dropLast() {
            guard case .encoding(let fraction) = update else { fatalError("Unexpected finishing update") }
            precondition(fraction > previous && fraction <= 1)
            previous = fraction
        }
        if needsIntermediateUpdate {
            precondition(updates.contains { update in
                if case .encoding(let fraction) = update { return fraction > 0 && fraction < 1 }
                return false
            })
        }
    }

    static func verifyLongGIF(source: URL, destination: URL) async throws {
        let range = CMTimeRange(start: CMTime(value: 7, timescale: 2), duration: CMTime(value: 8, timescale: 1))
        let settings = GIFSettings(fps: 12, outputSize: ExportSize(width: 160, height: 90), loops: true, lossy: true)
        let crop = CGRect(x: 160, y: 96, width: 640, height: 360)
        let prepared = try await VideoExport.prepareShortGIF(.init(source: source, range: range, settings: settings, crop: crop))
        precondition(prepared == nil, "A long GIF started a trial")
        try await VideoExport.gif.write(source: source, destination: destination, range: range,
                                        gifSettings: settings, crop: crop)
        let actual = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        precondition(actual > 0, "The long GIF had no output bytes")
        guard let gif = CGImageSourceCreateWithURL(destination as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(gif, 0, nil) else { fatalError("Could not decode GIF") }
        precondition(CGImageSourceGetCount(gif) == 96 && image.width == 160 && image.height == 90,
                     "The cropped GIF changed frame count or output dimensions")
        print("PASS a long cropped GIF skipped the trial and exported all 96 frames (\(actual) bytes)")
    }
}
