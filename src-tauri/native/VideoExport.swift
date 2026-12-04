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

    enum CollisionPolicy: Sendable { case replace, fail, number }

    enum ProgressUpdate: Equatable, Sendable {
        case encoding(Double)
        case finishing
    }

    typealias ProgressHandler = @MainActor @Sendable (ProgressUpdate) -> Void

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

    @discardableResult
    func write(source: URL, destination: URL, range: CMTimeRange, gifSettings: GIFSettings = GIFSettings(),
               crop: CGRect? = nil, muteAudio: Bool = false, size: ExportSize? = nil, fps: Int? = nil,
               loops: Bool? = nil, collisions: CollisionPolicy = .replace, progress: ProgressHandler? = nil) async throws -> URL {
        if collisions != .number { try Self.validateDestination(destination, for: source) }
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
                exporter.videoComposition = try await Self.composition(asset: asset, crop: crop, size: size, fps: fps).video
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
            try await Self.writeMP4(exporter, to: output, progress: progress)
            await progress?(.finishing)
        case .gif:
            var settings = gifSettings
            if let size { settings.outputSize = size }
            if let fps { settings.fps = fps }
            if let loops { settings.loops = loops }
            let count = Self.frameCount(for: range, settings: settings)
            try await Self.writeGIF(asset: asset, output: output, range: range, settings: settings,
                                    frameCount: count, frameRanges: [0..<count], crop: crop, progress: progress)
        case .av1, .webm, .apng:
            try await writeWithFFmpeg(source: source, output: output, range: range, crop: crop,
                                      size: size, fps: fps, muteAudio: muteAudio, loops: loops ?? true, progress: progress)
            await progress?(.finishing)
        }

        try Task.checkCancellation()
        return try Self.publish(output, to: destination, collisions: collisions)
    }

    private static func publish(_ output: URL, to destination: URL, collisions: CollisionPolicy) throws -> URL {
        let folder = destination.deletingLastPathComponent()
        let stem = destination.deletingPathExtension().lastPathComponent
        var candidate = destination
        var suffix = 1
        while true {
            // Claim the name only at publication so other exports cannot overwrite it.
            let result = collisions == .replace ? rename(output.path, candidate.path)
                : renamex_np(output.path, candidate.path, UInt32(RENAME_EXCL))
            if result == 0 { return candidate }
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            guard collisions == .number, code == .EEXIST else { throw POSIXError(code) }
            try Task.checkCancellation()
            suffix += 1
            candidate = folder.appendingPathComponent("\(stem) \(suffix)").appendingPathExtension(destination.pathExtension)
        }
    }

    private static func writeMP4(_ exporter: AVAssetExportSession, to output: URL,
                                 progress: ProgressHandler?) async throws {
        guard let progress else {
            try await exporter.export(to: output, as: .mp4)
            return
        }
        await progress(.encoding(0))
        let states = exporter.states(updateInterval: 0.2)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var previous = 0.0
                for await state in states {
                    guard !Task.isCancelled else { break }
                    if case .exporting(let stateProgress) = state {
                        let fraction = stateProgress.fractionCompleted
                        if fraction.isFinite, fraction > previous {
                            previous = fraction
                            await progress(.encoding(min(fraction, 1)))
                        }
                    }
                }
            }
            defer { group.cancelAll() }
            try await exporter.export(to: output, as: .mp4)
        }
    }

    private func writeWithFFmpeg(source: URL, output: URL, range: CMTimeRange, crop: CGRect?,
                                 size: ExportSize?, fps: Int?, muteAudio: Bool, loops: Bool,
                                 progress: ProgressHandler?) async throws {
        let executables = ExternalTool.executables("ffmpeg")
        guard var executable = executables.first else { throw ExportError.ffmpegRequired }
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
            arguments += ["-map", "0:a?"]
            if muteAudio { arguments += ["-af", "volume=0"] }
        }
        switch self {
        case .av1:
            let canUseSVT = (size?.width ?? Int(area.width)) >= 64 && (size?.height ?? Int(area.height)) >= 64
            let encoder = try await Self.av1Encoder(in: executables, canUseSVT: canUseSVT)
            executable = encoder.executable
            arguments += encoder.settings + ["-crf", "34", "-pix_fmt", "yuv420p",
                                             "-c:a", "aac", "-movflags", "+faststart"]
        case .webm:
            arguments += ["-c:v", "libvpx-vp9", "-b:v", "0", "-crf", "32", "-deadline", "good",
                          "-cpu-used", "4", "-pix_fmt", "yuv420p", "-c:a", "libopus"]
        case .apng: arguments += ["-c:v", "apng", "-plays", loops ? "0" : "1", "-f", "apng"]
        default: throw ExportError.unsupportedVideo
        }
        let fallbackExecutables = self == .av1 ? [] : Array(executables.dropFirst())
        let duration = range.duration.seconds
        guard let progress, duration.isFinite, duration > 0 else {
            _ = try await ExternalTool.run(executable, arguments: arguments + [output.path],
                                           fallbackExecutables: fallbackExecutables)
            return
        }
        let report = output.deletingLastPathComponent().appending(path: "progress")
        try Data().write(to: report)
        arguments += ["-stats_period", "0.2", "-progress", report.path]
        await progress(.encoding(0))
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                await Self.monitorFFmpeg(report, duration: duration, progress: progress)
            }
            defer { group.cancelAll() }
            _ = try await ExternalTool.run(executable, arguments: arguments + [output.path],
                                           fallbackExecutables: fallbackExecutables)
        }
    }

    private static func monitorFFmpeg(_ report: URL, duration: Double, progress: ProgressHandler) async {
        guard let file = try? FileHandle(forReadingFrom: report) else { return }
        defer { try? file.close() }
        let key = "out_time_us="
        var pending = Data()
        var previous = 0.0
        do {
            while !Task.isCancelled {
                if let chunk = try file.read(upToCount: 4096) {
                    pending.append(chunk)
                    if let newline = pending.lastIndex(of: 0x0a) {
                        let lines = String(decoding: pending[..<newline], as: UTF8.self).split(separator: "\n")
                        pending.removeSubrange(...newline)
                        if let line = lines.last(where: { $0.hasPrefix(key) }),
                           let microseconds = Int64(line.dropFirst(key.count)) {
                            let fraction = min(Double(microseconds) / 1_000_000 / duration, 1)
                            if fraction > previous {
                                previous = fraction
                                await progress(.encoding(fraction))
                            }
                        }
                    }
                }
                try await Task.sleep(for: .milliseconds(200))
            }
        } catch {
            // The progress file is advisory. The process exit status still determines the result.
        }
    }

    private static func av1Encoder(in executables: [URL], canUseSVT: Bool) async throws -> (executable: URL, settings: [String]) {
        var listedEncoders = false
        var firstError: (any Error)?
        for executable in executables {
            do {
                let output = try await ExternalTool.run(executable, arguments: ["-hide_banner", "-encoders"])
                let names = String(decoding: output, as: UTF8.self).split(separator: "\n")
                    .compactMap { $0.split(whereSeparator: \.isWhitespace).dropFirst().first }
                listedEncoders = true
                if canUseSVT, names.contains("libsvtav1") {
                    return (executable, ["-c:v", "libsvtav1", "-preset", "10"])
                }
                if names.contains("libaom-av1") {
                    return (executable, ["-c:v", "libaom-av1", "-cpu-used", "8"])
                }
            } catch {
                try Task.checkCancellation()
                if firstError == nil { firstError = error }
            }
        }
        if !listedEncoders, let firstError { throw firstError }
        throw canUseSVT ? ExportError.av1EncoderRequired : ExportError.av1Size
    }

    static func estimateGIF(source: URL, range: CMTimeRange, settings: GIFSettings, crop: CGRect? = nil) async throws -> Int64 {
        let count = frameCount(for: range, settings: settings)
        let sampleLength = max(1, settings.fps)
        let frameRanges = count <= sampleLength * 3
            ? [0..<count]
            : [0, (count - sampleLength) / 2, count - sampleLength]
                .map { $0..<($0 + sampleLength) }
        let sampledCount = frameRanges.reduce(0) { $0 + $1.count }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Kap2-estimate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("sample.gif")
        let asset = AVURLAsset(url: source)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        try await writeGIF(asset: asset, output: output, range: range,
                           settings: settings, frameCount: count, frameRanges: frameRanges, crop: crop, deadline: deadline)
        let bytes = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes > 0 else { throw ExportError.cannotWriteGIF }
        guard sampledCount < count else { return Int64(bytes) }

        // Headers and the first full frame contribute a fixed cost, especially for static clips.
        let first = directory.appendingPathComponent("first.gif")
        try await writeGIF(asset: asset, output: first, range: range,
                           settings: settings, frameCount: count, frameRanges: [0..<1], crop: crop, deadline: deadline)
        let firstBytes = min(bytes, try first.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let variableBytes = Double(bytes - firstBytes) * Double(count - 1) / Double(sampledCount - 1)
        return Int64(firstBytes) + Int64(variableBytes.rounded())
    }

    private static func frameCount(for range: CMTimeRange, settings: GIFSettings) -> Int {
        max(2, Int(ceil(range.duration.seconds * Double(settings.fps))))
    }

    private static func writeGIF(
        asset: AVURLAsset, output: URL, range: CMTimeRange, settings: GIFSettings,
        frameCount: Int, frameRanges: [Range<Int>], crop: CGRect?, deadline: ContinuousClock.Instant? = nil,
        progress: ProgressHandler? = nil
    ) async throws {
        let interval = range.duration.seconds / Double(frameCount)
        let imageCount = frameRanges.reduce(0) { $0 + $1.count }
        guard let writer = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString, imageCount, nil)
        else { throw ExportError.cannotWriteGIF }
        if settings.loops {
            CGImageDestinationSetProperties(writer, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
            ] as CFDictionary)
        }

        let (track, video) = try await composition(asset: asset, crop: crop, size: settings.outputSize, fps: nil,
                                                   maximumSide: settings.longestSide)
        let context = CIContext(options: [.cacheIntermediates: false])
        func time(of index: Int) -> CMTime {
            range.start + CMTime(seconds: Double(index) * interval, preferredTimescale: 60_000)
        }
        func checkBudget() throws {
            try Task.checkCancellation()
            if let deadline, ContinuousClock.now >= deadline { throw ExportError.estimateTimedOut }
        }

        await progress?(.encoding(0))
        var nextUpdate = ContinuousClock.now
        for frames in frameRanges {
            try checkBudget()
            // A sequential reader only decodes the keyframe pre-roll once per sampled range.
            let start = max(.zero, time(of: frames.lowerBound) - video.frameDuration)
            let end = min(range.end, time(of: frames.upperBound))
            var reader = try GIFFrameReader(asset: asset, track: track, composition: video,
                                            range: CMTimeRange(start: start, end: end))
            defer { reader.cancel() }
            for index in frames {
                try checkBudget()
                let source = CIImage(cvPixelBuffer: try reader.pixelBuffer(at: time(of: index)))
                let frame = settings.lossy
                    ? source.applyingFilter("CIColorPosterize", parameters: ["inputLevels": 6])
                    : source
                guard let image = context.createCGImage(frame, from: frame.extent) else {
                    throw ExportError.cannotWriteGIF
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
                if let progress, ContinuousClock.now >= nextUpdate {
                    nextUpdate = .now.advanced(by: .milliseconds(200))
                    await progress(.encoding(Double(index + 1) / Double(frameCount)))
                }
            }
        }
        await progress?(.finishing)
        try checkBudget()
        guard CGImageDestinationFinalize(writer) else { throw ExportError.cannotWriteGIF }
        try checkBudget()
    }

    private struct GIFFrameReader {
        private let reader: AVAssetReader
        private let output: AVAssetReaderVideoCompositionOutput
        private var current: CMSampleBuffer?
        private var next: CMSampleBuffer?

        init(asset: AVAsset, track: AVAssetTrack, composition: AVVideoComposition, range: CMTimeRange) throws {
            reader = try AVAssetReader(asset: asset)
            output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ])
            output.videoComposition = composition
            output.alwaysCopiesSampleData = false
            reader.timeRange = range
            guard reader.canAdd(output) else { throw ExportError.unsupportedVideo }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? ExportError.unsupportedVideo }
            next = output.copyNextSampleBuffer()
        }

        mutating func pixelBuffer(at time: CMTime) throws -> CVPixelBuffer {
            while let frame = next, frame.presentationTimeStamp <= time {
                current = frame
                next = output.copyNextSampleBuffer()
            }
            if reader.status == .failed { throw reader.error ?? ExportError.cannotWriteGIF }
            guard let pixels = (current ?? next)?.imageBuffer else { throw ExportError.cannotWriteGIF }
            return pixels
        }

        func cancel() { reader.cancelReading() }
    }

    private static func validArea(_ crop: CGRect?, bounds: CGSize) throws -> CGRect {
        let frame = CGRect(origin: .zero, size: bounds)
        let area = crop ?? frame
        guard area.width >= 2, area.height >= 2, frame.contains(area) else { throw ExportError.invalidCrop }
        return area
    }

    private static func composition(asset: AVURLAsset, crop: CGRect?, size: ExportSize?, fps: Int?,
                                    maximumSide: Int? = nil) async throws -> (track: AVAssetTrack, video: AVVideoComposition) {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ExportError.unsupportedVideo
        }
        let geometry = try await VideoGeometry.load(track)
        let area = try validArea(crop, bounds: geometry.size)
        var output = size?.size ?? area.size
        let longestSide = max(output.width, output.height)
        if size == nil, let maximumSide, maximumSide > 0, CGFloat(maximumSide) < longestSide {
            let ratio = CGFloat(maximumSide) / longestSide
            output = CGSize(width: max(1, (output.width * ratio).rounded(.down)),
                            height: max(1, (output.height * ratio).rounded(.down)))
        }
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
        return (track, composition)
    }

    private enum ExportError: Kap2DisplayError {
        case unsupportedVideo, cannotWriteGIF, originalRecording, estimateTimedOut, invalidCrop, ffmpegRequired
        case av1EncoderRequired, av1Size

        var localizationKey: String {
            switch self {
            case .originalRecording: "export.error.original"
            case .unsupportedVideo: "export.error.encode"
            case .invalidCrop: "export.error.crop"
            case .estimateTimedOut: "export.error.estimateTimeout"
            case .cannotWriteGIF: "export.error.gif"
            case .ffmpegRequired: "export.error.ffmpeg"
            case .av1EncoderRequired: "export.error.av1Encoder"
            case .av1Size: "export.error.av1Size"
            }
        }
    }
}
