import AVFoundation
import Foundation

@main
struct VerifyExport {
    static func main() async throws {
        let directory = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        let source = directory.appending(path: "fixture.mp4")
        let cropped = directory.appending(path: "cropped.mp4")
        try await VideoExport.mp4.write(source: source, destination: cropped,
            range: CMTimeRange(start: CMTime(value: 2, timescale: 1), duration: CMTime(value: 3, timescale: 1)),
            crop: CGRect(x: 240, y: 120, width: 480, height: 270))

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
            try await conversion.value
            fatalError("A canceled conversion completed")
        } catch is CancellationError {}

        let remaining = try files.contentsOfDirectory(atPath: directory.path)
        let result = try Data(contentsOf: destination)
        precondition(result == previous)
        precondition(remaining.allSatisfy { !$0.hasPrefix(".Kap2-export-") })
        print("PASS export cancellation preserved the destination and removed staging files")

        let exclusive = directory.appending(path: "existing.mp4")
        try previous.write(to: exclusive)
        do {
            let firstSecond = CMTimeRange(start: .zero, duration: min(duration, CMTime(value: 1, timescale: 1)))
            try await VideoExport.mp4.write(source: source, destination: exclusive, range: firstSecond,
                                            replaceExisting: false)
            fatalError("An exclusive export replaced an existing file")
        } catch let error as POSIXError where error.code == .EEXIST {}
        let retained = try Data(contentsOf: exclusive)
        precondition(retained == previous)
        print("PASS exclusive export preserved the existing destination")
    }
}
