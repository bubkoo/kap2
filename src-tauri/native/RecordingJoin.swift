import AVFoundation

enum RecordingJoin {
    static func write(_ segments: [URL], to destination: URL, preferredFrameRate: Int? = nil,
                      progress: @escaping @Sendable (Double) async -> Void = { _ in }) async throws {
        let composition = AVMutableComposition()
        var cursor = CMTime.zero
        var frameRate: Float = 30
        var destinationTracks: [AVMediaType: [AVMutableCompositionTrack]] = [:]
        for url in segments {
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let duration = try await asset.load(.duration)
            let video = try await asset.loadTracks(withMediaType: .video)
            guard duration.isNumeric, duration > .zero, !video.isEmpty else {
                throw JoinError.invalidSegment
            }
            if preferredFrameRate == nil, let track = video.first,
               let rate = try? await track.load(.nominalFrameRate), rate.isFinite {
                frameRate = max(frameRate, min(240, rate))
            }
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let segmentRange = CMTimeRange(start: .zero, duration: duration)
            for (type, tracks) in [(AVMediaType.video, video), (.audio, audio)] {
                var targets = destinationTracks[type, default: []]
                for (index, track) in tracks.enumerated() {
                    if index == targets.count {
                        guard let target = composition.addMutableTrack(withMediaType: type,
                                                                       preferredTrackID: kCMPersistentTrackID_Invalid) else {
                            throw JoinError.cannotExport
                        }
                        target.preferredTransform = try await track.load(.preferredTransform)
                        targets.append(target)
                    }
                    let range = try await track.load(.timeRange).intersection(segmentRange)
                    let target = targets[index]
                    if !range.isEmpty {
                        let position = cursor + range.start
                        if target.timeRange.end < position {
                            target.insertEmptyTimeRange(CMTimeRange(start: target.timeRange.end, end: position))
                        }
                        try target.insertTimeRange(range, of: track, at: position)
                    }
                }
                destinationTracks[type] = targets
            }
            cursor = cursor + duration
        }
        guard let writer = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw JoinError.cannotExport
        }
        // Explicit processing prevents compressed preroll and AAC padding from crossing joins.
        let video = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: composition)
        let rate = preferredFrameRate ?? Int(frameRate.rounded())
        video.frameDuration = CMTime(value: 1, timescale: CMTimeScale(min(240, max(1, rate))))
        video.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        writer.videoComposition = video
        let mix = AVMutableAudioMix()
        mix.inputParameters = destinationTracks[.audio, default: []].map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(1, at: .zero)
            return parameters
        }
        writer.audioMix = mix
        writer.shouldOptimizeForNetworkUse = true
        let states = writer.states(updateInterval: 1)
        let monitor = Task {
            for await state in states {
                if case let .exporting(value) = state { await progress(value.fractionCompleted) }
            }
        }
        defer { monitor.cancel() }
        do {
            try await writer.export(to: destination, as: .mp4)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private enum JoinError: LocalizedError {
        case invalidSegment, cannotExport

        var errorDescription: String? {
            switch self {
            case .invalidSegment: "A recording segment contains no usable video."
            case .cannotExport: "Could not join the recording segments."
            }
        }
    }
}
