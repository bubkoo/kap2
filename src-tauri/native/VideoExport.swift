import AVFoundation
import CoreImage
import Darwin
import ImageIO
import UniformTypeIdentifiers

struct GIFSettings: Sendable {
    var longestSide = 720
    var fps = 12
    var outputSize: ExportSize?
    var loops = true
    var lossy = false
}

struct ExportSize: Sendable {
    let width: Int
    let height: Int
    var size: CGSize { CGSize(width: width, height: height) }
}

enum VideoExport: String, CaseIterable, Codable, Sendable {
    case mp4, hevc, av1, webm, gif, apng

    var title: String {
        switch self {
        case .mp4: "MP4 (H.264)"
        case .hevc: "MP4 (H.265)"
        case .av1: "MP4 (AV1)"
        case .webm: "WebM"
        case .gif: "GIF"
        case .apng: "APNG"
        }
    }

    var fileExtension: String { self == .av1 || self == .hevc ? "mp4" : rawValue }
    var isAnimatedImage: Bool { self == .gif || self == .apng }
    var needsFFmpeg: Bool { self == .av1 || self == .webm || self == .apng }
    var contentType: UTType {
        switch self {
        case .gif: .gif
        case .apng: UTType(filenameExtension: "apng") ?? .png
        case .webm: UTType(filenameExtension: "webm") ?? .movie
        default: .mpeg4Movie
        }
    }

    static func validateDestination(_ destination: URL, for source: URL) throws {
        let sourceID = try source.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject
        let destinationID = (try? destination.resourceValues(forKeys: [.fileResourceIdentifierKey]))?
            .fileResourceIdentifier as? NSObject
        guard source.resolvingSymlinksInPath() != destination.resolvingSymlinksInPath(),
              sourceID == nil || destinationID == nil || sourceID != destinationID else {
            throw ExportError.originalRecording
        }
    }

    func write(source: URL, destination: URL, range: CMTimeRange, gifSettings: GIFSettings = GIFSettings(),
               crop: CGRect? = nil, muteAudio: Bool = false, size: ExportSize? = nil, fps: Int? = nil,
               loops: Bool? = nil, replaceExisting: Bool = true) async throws {
        try Self.validateDestination(destination, for: source)
        let files = FileManager.default
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".Kap2-export-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        let output = staging.appendingPathComponent("output").appendingPathExtension(fileExtension)
        let asset = AVURLAsset(url: source)

        try Task.checkCancellation()
        switch self {
        case .mp4, .hevc:
            let preset = self == .hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
            guard let exporter = AVAssetExportSession(asset: asset, presetName: preset), exporter.supportedFileTypes.contains(.mp4)
            else { throw ExportError.unsupportedVideo }
            exporter.timeRange = range
            if crop != nil || size != nil || fps != nil {
                exporter.videoComposition = try await Self.composition(asset: asset, crop: crop, size: size, fps: fps)
            }
            if muteAudio {
                let mix = AVMutableAudioMix()
                mix.inputParameters = try await asset.loadTracks(withMediaType: .audio).map { track in
                    let input = AVMutableAudioMixInputParameters(track: track)
                    input.setVolume(0, at: .zero)
                    return input
                }
                exporter.audioMix = mix
            }
            try await exporter.export(to: output, as: .mp4)
        case .gif:
            var settings = gifSettings
            if let size { settings.outputSize = size }
            if let fps { settings.fps = fps }
            if let loops { settings.loops = loops }
            let count = Self.frameCount(for: range, settings: settings)
            try await Self.writeGIF(asset: asset, output: output, range: range, settings: settings,
                                    frameCount: count, indices: 0..<count, crop: crop)
        case .av1, .webm, .apng:
            try await writeWithFFmpeg(source: source, output: output, range: range, crop: crop,
                                      size: size, fps: fps, muteAudio: muteAudio, loops: loops ?? true)
        }

        try Task.checkCancellation()
        // Stage on the destination volume and atomically publish after encoding.
        let published = replaceExisting
            ? rename(output.path, destination.path)
            : renamex_np(output.path, destination.path, UInt32(RENAME_EXCL))
        guard published == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func writeWithFFmpeg(source: URL, output: URL, range: CMTimeRange, crop: CGRect?,
                                 size: ExportSize?, fps: Int?, muteAudio: Bool, loops: Bool) async throws {
        guard let executable = ExternalTool.executable("ffmpeg") else { throw ExportError.ffmpegRequired }
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ExportError.unsupportedVideo }
        let geometry = try await VideoGeometry.load(track)
        let area = try Self.validArea(crop, bounds: geometry.size)
        var filters: [String] = []
        if crop != nil {
            filters.append("crop=\(Int(area.width)):\(Int(area.height)):\(Int(area.minX)):\(Int(area.minY)):exact=1")
        }
        if let size { filters.append("scale=\(size.width):\(size.height):flags=lanczos") }
        filters.append("setsar=1")
        if let fps { filters.append("fps=\(fps)") }
        var arguments = ["-hide_banner", "-loglevel", "error", "-nostdin", "-ss", String(range.start.seconds),
                         "-i", source.path, "-t", String(range.duration.seconds), "-map", "0:v:0",
                         "-vf", filters.joined(separator: ",")]
        if isAnimatedImage { arguments += ["-an"] }
        else {
            arguments += ["-map", "0:a:0?"]
            if muteAudio { arguments += ["-af", "volume=0"] }
        }
        switch self {
        case .av1:
            let useSVT = (size?.width ?? Int(area.width)) >= 64 && (size?.height ?? Int(area.height)) >= 64
            if !useSVT {
                let encoders = try await ExternalTool.run(executable, arguments: ["-hide_banner", "-encoders"])
                guard String(decoding: encoders, as: UTF8.self).contains(" libaom-av1 ") else {
                    throw ExportError.av1Size
                }
            }
            let settings = useSVT ? ["-c:v", "libsvtav1", "-preset", "10"] : ["-c:v", "libaom-av1", "-cpu-used", "8"]
            arguments += settings + ["-crf", "34", "-pix_fmt", "yuv420p",
                          "-c:a", "aac", "-movflags", "+faststart"]
        case .webm:
            arguments += ["-c:v", "libvpx-vp9", "-b:v", "0", "-crf", "32", "-deadline", "good",
                          "-cpu-used", "4", "-pix_fmt", "yuv420p", "-c:a", "libopus"]
        case .apng: arguments += ["-c:v", "apng", "-plays", loops ? "0" : "1", "-f", "apng"]
        default: throw ExportError.unsupportedVideo
        }
        _ = try await ExternalTool.run(executable, arguments: arguments + [output.path])
    }

    static func estimateGIF(source: URL, range: CMTimeRange, settings: GIFSettings, crop: CGRect? = nil) async throws -> Int64 {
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
                           settings: settings, frameCount: count, indices: indices, crop: crop, deadline: deadline)
        let bytes = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes > 0 else { throw ExportError.cannotWriteGIF }
        guard indices.count < count else { return Int64(bytes) }

        // Headers and the first full frame contribute a fixed cost, especially for static clips.
        let first = directory.appendingPathComponent("first.gif")
        try await writeGIF(asset: asset, output: first, range: range,
                           settings: settings, frameCount: count, indices: 0..<1, crop: crop, deadline: deadline)
        let firstBytes = min(bytes, try first.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let variableBytes = Double(bytes - firstBytes) * Double(count - 1) / Double(indices.count - 1)
        return Int64(firstBytes) + Int64(variableBytes.rounded())
    }

    private static func frameCount(for range: CMTimeRange, settings: GIFSettings) -> Int {
        max(2, Int(ceil(range.duration.seconds * Double(settings.fps))))
    }

    private static func writeGIF(
        asset: AVURLAsset, output: URL, range: CMTimeRange, settings: GIFSettings,
        frameCount: Int, indices: some Collection<Int>, crop: CGRect?, deadline: ContinuousClock.Instant? = nil
    ) async throws {
        let interval = range.duration.seconds / Double(frameCount)
        guard let writer = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString, indices.count, nil)
        else { throw ExportError.cannotWriteGIF }
        if settings.loops {
            CGImageDestinationSetProperties(writer, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
            ] as CFDictionary)
        }

        let generator = AVAssetImageGenerator(asset: asset)
        if crop != nil || settings.outputSize != nil {
            generator.videoComposition = try await composition(asset: asset, crop: crop, size: settings.outputSize, fps: nil)
        } else {
            generator.appliesPreferredTrackTransform = true
        }
        if settings.outputSize == nil { generator.maximumSize = CGSize(width: settings.longestSide, height: settings.longestSide) }
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let colorContext = settings.lossy ? CIContext(options: [.cacheIntermediates: false]) : nil
        for index in indices {
            try Task.checkCancellation()
            if let deadline, ContinuousClock.now >= deadline { throw ExportError.estimateTimedOut }
            let offset = CMTime(seconds: Double(index) * interval, preferredTimescale: 60_000)
            let (sourceImage, _) = try await generator.image(at: range.start + offset)
            let image: CGImage
            if let colorContext {
                let reduced = CIImage(cgImage: sourceImage).applyingFilter("CIColorPosterize", parameters: ["inputLevels": 6])
                guard let rendered = colorContext.createCGImage(reduced, from: reduced.extent) else {
                    throw ExportError.cannotWriteGIF
                }
                image = rendered
            } else {
                image = sourceImage
            }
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

    private static func validArea(_ crop: CGRect?, bounds: CGSize) throws -> CGRect {
        let frame = CGRect(origin: .zero, size: bounds)
        let area = crop ?? frame
        guard area.width >= 2, area.height >= 2, frame.contains(area) else { throw ExportError.invalidCrop }
        return area
    }

    private static func composition(asset: AVURLAsset, crop: CGRect?, size: ExportSize?, fps: Int?) async throws -> AVVideoComposition {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ExportError.unsupportedVideo
        }
        let geometry = try await VideoGeometry.load(track)
        let area = try validArea(crop, bounds: geometry.size)
        let output = size?.size ?? area.size
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        let translation = CGAffineTransform(translationX: -area.minX, y: -area.minY)
        let scale = CGAffineTransform(scaleX: output.width / area.width, y: output.height / area.height)
        layer.setTransform(geometry.transform.concatenating(translation).concatenating(scale), at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.layerInstructions = [layer]
        instruction.timeRange = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
        let composition = AVMutableVideoComposition()
        composition.instructions = [instruction]
        composition.renderSize = output
        let nominal = if let fps { Float(fps) } else { try await track.load(.nominalFrameRate) }
        composition.frameDuration = nominal > 0
            ? CMTime(seconds: 1 / Double(nominal), preferredTimescale: 60_000)
            : CMTime(value: 1, timescale: 30)
        return composition
    }

    private enum ExportError: LocalizedError {
        case unsupportedVideo, cannotWriteGIF, originalRecording, estimateTimedOut, invalidCrop, ffmpegRequired, av1Size

        var errorDescription: String? {
            switch self {
            case .originalRecording: "Choose a different file name to preserve the original recording."
            case .unsupportedVideo: "Could not encode this video."
            case .invalidCrop: "The crop extends beyond the video frame."
            case .estimateTimedOut: "Estimate timed out. Try a smaller size or lower frame rate."
            case .cannotWriteGIF: "Could not create the GIF."
            case .ffmpegRequired: "FFmpeg is required for this format. Install it to enable the conversion."
            case .av1Size: "The installed AV1 encoder needs a width and height of at least 64 pixels."
            }
        }
    }
}
