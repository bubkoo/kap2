import AVFoundation
import Darwin
import ImageIO
import UniformTypeIdentifiers

struct GIFSettings: Sendable {
    var longestSide = 720
    var fps = 12
}

enum VideoExport: String {
    case mp4, gif

    var contentType: UTType { self == .mp4 ? .mpeg4Movie : .gif }

    func write(source: URL, destination: URL, range: CMTimeRange, gifSettings: GIFSettings = GIFSettings()) async throws {
        let files = FileManager.default
        let sourceID = try source.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject
        let destinationID = (try? destination.resourceValues(forKeys: [.fileResourceIdentifierKey]))?
            .fileResourceIdentifier as? NSObject
        guard source.resolvingSymlinksInPath() != destination.resolvingSymlinksInPath(),
              sourceID == nil || destinationID == nil || sourceID != destinationID else {
            throw ExportError.originalRecording
        }
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".Kap2-export-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        let output = staging.appendingPathComponent("output").appendingPathExtension(rawValue)
        let asset = AVURLAsset(url: source)

        try Task.checkCancellation()
        switch self {
        case .mp4:
            guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality)
            else { throw ExportError.unsupportedVideo }
            exporter.timeRange = range
            try await exporter.export(to: output, as: .mp4)
        case .gif:
            let count = Self.frameCount(for: range, settings: gifSettings)
            try await Self.writeGIF(asset: asset, output: output, range: range, settings: gifSettings,
                                    frameCount: count, indices: 0..<count)
        }

        try Task.checkCancellation()
        // Stage on the destination volume and atomically publish after encoding.
        guard rename(output.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func estimateGIF(source: URL, range: CMTimeRange, settings: GIFSettings) async throws -> Int64 {
        let count = frameCount(for: range, settings: settings)
        let sampleLength = 16
        let indices = count <= sampleLength * 3
            ? Array(0..<count)
            : [0, (count - sampleLength) / 2, count - sampleLength]
                .flatMap { Array($0..<($0 + sampleLength)) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Kap2-estimate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("sample.gif")
        let asset = AVURLAsset(url: source)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        try await writeGIF(asset: asset, output: output, range: range,
                           settings: settings, frameCount: count, indices: indices, deadline: deadline)
        let bytes = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes > 0 else { throw ExportError.cannotWriteGIF }
        guard indices.count < count else { return Int64(bytes) }

        // Headers and the first full frame contribute a fixed cost, especially for static clips.
        let first = directory.appendingPathComponent("first.gif")
        try await writeGIF(asset: asset, output: first, range: range,
                           settings: settings, frameCount: count, indices: 0..<1, deadline: deadline)
        let firstBytes = min(bytes, try first.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let variableBytes = Double(bytes - firstBytes) * Double(count - 1) / Double(indices.count - 1)
        return Int64(firstBytes) + Int64(variableBytes.rounded())
    }

    private static func frameCount(for range: CMTimeRange, settings: GIFSettings) -> Int {
        max(2, Int(ceil(range.duration.seconds * Double(settings.fps))))
    }

    private static func writeGIF(
        asset: AVURLAsset, output: URL, range: CMTimeRange, settings: GIFSettings,
        frameCount: Int, indices: some Collection<Int>, deadline: ContinuousClock.Instant? = nil
    ) async throws {
        let interval = range.duration.seconds / Double(frameCount)
        guard let writer = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString, indices.count, nil)
        else { throw ExportError.cannotWriteGIF }
        CGImageDestinationSetProperties(writer, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: settings.longestSide, height: settings.longestSide)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for index in indices {
            try Task.checkCancellation()
            if let deadline, ContinuousClock.now >= deadline { throw ExportError.estimateTimedOut }
            let offset = CMTime(seconds: Double(index) * interval, preferredTimescale: 60_000)
            let (image, _) = try await generator.image(at: range.start + offset)
            // GIF stores delays in centiseconds. Round cumulative boundaries to avoid drift.
            let delay = ((Double(index + 1) * interval * 100).rounded() -
                         (Double(index) * interval * 100).rounded()) / 100
            CGImageDestinationAddImage(writer, image, [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay,
                    kCGImagePropertyGIFUnclampedDelayTime: delay
                ]
            ] as CFDictionary)
        }
        try Task.checkCancellation()
        guard CGImageDestinationFinalize(writer) else { throw ExportError.cannotWriteGIF }
        if let deadline, ContinuousClock.now >= deadline { throw ExportError.estimateTimedOut }
    }

    private enum ExportError: LocalizedError {
        case unsupportedVideo, cannotWriteGIF, originalRecording, estimateTimedOut

        var errorDescription: String? {
            switch self {
            case .originalRecording: "请选择其他文件名，原始录制需要保留。"
            case .unsupportedVideo: "无法编码这段 MP4。"
            case .estimateTimedOut: "预估超时，请尝试较小尺寸或较低帧率。"
            case .cannotWriteGIF: "无法生成 GIF。"
            }
        }
    }
}
