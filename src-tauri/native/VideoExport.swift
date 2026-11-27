import AVFoundation
import Darwin
import ImageIO
import UniformTypeIdentifiers

enum VideoExport: String {
    case mp4, gif

    var contentType: UTType { self == .mp4 ? .mpeg4Movie : .gif }

    func write(source: URL, destination: URL, range: CMTimeRange) async throws {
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
            try await writeGIF(asset: asset, output: output, range: range)
        }

        try Task.checkCancellation()
        // Stage on the destination volume and atomically publish after encoding.
        guard rename(output.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func writeGIF(asset: AVURLAsset, output: URL, range: CMTimeRange) async throws {
        let step = 1.0 / 12
        let length = range.duration.seconds
        let count = max(2, Int(ceil(length / step)))
        let interval = length / Double(count)
        guard let writer = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString, count, nil)
        else { throw ExportError.cannotWriteGIF }
        CGImageDestinationSetProperties(writer, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for index in 0..<count {
            try Task.checkCancellation()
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
    }

    private enum ExportError: LocalizedError {
        case unsupportedVideo, cannotWriteGIF, originalRecording

        var errorDescription: String? {
            switch self {
            case .originalRecording: "请选择其他文件名，原始录制需要保留。"
            case .unsupportedVideo: "无法编码这段 MP4。"
            case .cannotWriteGIF: "无法生成 GIF。"
            }
        }
    }
}
