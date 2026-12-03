import AVFoundation
import os
import ScreenCaptureKit
import VideoToolbox

// All sample processing and asset writer calls run on the stream's serial queue.
final class ScreenRecordingWriter: NSObject, SCStreamOutput, @unchecked Sendable {
    enum Event {
        case started
        case finished((any Error)?)
    }

    let queue = DispatchQueue(label: "com.bubkoo.kap2.screen-writer", qos: .userInitiated)
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let isVideoInputReady: @Sendable (AVAssetWriterInput) -> Bool
    private let audioTypes: [SCStreamOutputType]
    private let frameDuration: CMTime
    private let onEvent: @MainActor @Sendable (Event) -> Void

    private struct AudioTrack {
        let input: AVAssetWriterInput
        let format: AVAudioFormat
        var sourceFormat: CMFormatDescription?
        var converter: AVAudioConverter?
        var end: CMTime
        var silenceEnd: CMTime?

        mutating func normalize(_ buffer: CMSampleBuffer) throws -> CMSampleBuffer? {
            // The encoder's PCM format stays fixed once writing starts, including when
            // the first real samples arrive after a track has begun with silence.
            if let source = buffer.formatDescription, source !== sourceFormat {
                if sourceFormat.map({ CFEqual($0, source) }) != true {
                    let incoming = AVAudioFormat(cmAudioFormatDescription: source)
                    if incoming == format {
                        converter = nil
                    } else {
                        guard let conversion = AVAudioConverter(from: incoming, to: format)
                        else { throw WriterError.configuration }
                        conversion.primeMethod = .none
                        converter = conversion
                    }
                }
                sourceFormat = source
            }
            guard let converter else { return buffer }
            let count = AVAudioFrameCount(buffer.numSamples)
            let capacity = AVAudioFrameCount(ceil(Double(count) * format.sampleRate / converter.inputFormat.sampleRate))
            guard let source = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: count),
                  let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)
            else { throw WriterError.configuration }
            source.frameLength = count
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(buffer, at: 0, frameCount: Int32(count),
                into: source.mutableAudioBufferList) == noErr else { throw WriterError.write }
            // The copied PCM buffer is handed to the converter once through the input block.
            let pending = OSAllocatedUnfairLock(uncheckedState: Optional(source))
            var error: NSError?
            let status = converter.convert(to: result, error: &error) { _, status in
                let next = pending.withLockUnchecked { buffer in
                    let sample = buffer
                    buffer = nil
                    return sample
                }
                status.pointee = next == nil ? .noDataNow : .haveData
                return next
            }
            guard status != .error else { throw error ?? WriterError.write }
            guard result.frameLength > 0 else { return nil }
            guard let sample = ScreenRecordingWriter.makeAudioSample(result, at: buffer.presentationTimeStamp)
            else { throw WriterError.write }
            return sample
        }
    }

    private static let audioLag = CMTime(value: 1, timescale: 2)
    private static let heartbeat = CMTime(value: 1, timescale: 1)
    private var audioTracks: [SCStreamOutputType: AudioTrack] = [:]
    private var pendingAudio: [SCStreamOutputType: [CMSampleBuffer]] = [:]
    private var firstVideo: CMSampleBuffer?
    private var lastVideo: CMSampleBuffer?
    private var startTime: CMTime?
    private var audioCheckpoint: CMTime?
    private var captureClock: CMClock?
    private var heartbeatTimer: DispatchSourceTimer?
    private var closing = false

    init(url: URL, width: Int, height: Int, frameDuration: CMTime, prefersHEVC: Bool,
         systemAudio: Bool, microphone: Bool,
         isVideoInputReady: @escaping @Sendable (AVAssetWriterInput) -> Bool = { $0.isReadyForMoreMediaData },
         onEvent: @escaping @MainActor @Sendable (Event) -> Void) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.initialMovieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        writer.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        if !prefersHEVC || !writer.canApply(outputSettings: settings, forMediaType: .video) {
            settings[AVVideoCodecKey] = AVVideoCodecType.h264
        }
        settings[AVVideoEncoderSpecificationKey] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: true,
        ]
        settings[AVVideoCompressionPropertiesKey] = [
            AVVideoExpectedSourceFrameRateKey: 1 / frameDuration.seconds,
            AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
            AVVideoAllowFrameReorderingKey: false,
            kVTCompressionPropertyKey_RealTime as String: true,
        ]
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { throw WriterError.configuration }
        writer.add(videoInput)
        self.writer = writer
        self.isVideoInputReady = isVideoInputReady
        self.frameDuration = frameDuration
        var types: [SCStreamOutputType] = []
        if systemAudio { types.append(.audio) }
        if microphone { types.append(.microphone) }
        audioTypes = types
        self.onEvent = onEvent
        super.init()
    }

    func attach(to stream: SCStream) throws {
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        for type in audioTypes {
            try stream.addStreamOutput(self, type: type, sampleHandlerQueue: queue)
        }
    }

    func prepare() async throws {
        // The audio inputs need format hints from the stream. A video-only writer can
        // initialize its encoder before ScreenCaptureKit starts delivering frames.
        guard audioTypes.isEmpty else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async {
                if self.writer.startWriting() {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: self.writer.error ?? WriterError.write)
                }
            }
        }
    }

    func cancelBeforeCapture() {
        queue.async {
            if self.writer.status == .writing { self.writer.cancelWriting() }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if captureClock == nil, !closing { captureClock = stream.synchronizationClock }
        append(buffer, type: type)
    }

    func finish(at time: CMTime?) {
        queue.async { self.finishOnQueue(at: time) }
    }

    // Called on the writer queue, including by the capture regression fixture.
    func append(_ buffer: CMSampleBuffer, type: SCStreamOutputType) {
        guard !closing, buffer.isValid, CMSampleBufferDataIsReady(buffer),
              buffer.presentationTimeStamp.isNumeric else { return }
        if type == .screen {
            guard buffer.imageBuffer != nil else { return }
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as NSArray?,
               let info = attachments.firstObject as? NSDictionary,
               let rawStatus = info[SCStreamFrameInfo.status.rawValue] as? Int, rawStatus != SCFrameStatus.complete.rawValue {
                return
            }
        } else {
            guard audioTypes.contains(type), buffer.numSamples > 0 else { return }
        }

        guard let startTime else {
            if type == .screen {
                if firstVideo == nil {
                    firstVideo = buffer
                    // Give both audio sources a chance to supply their actual input format.
                    queue.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in self?.startWriting() }
                }
            } else {
                if (pendingAudio[type]?.count ?? 0) == 64 { pendingAudio[type]?.removeFirst() }
                pendingAudio[type, default: []].append(buffer)
            }
            if audioTypes.allSatisfy({ pendingAudio[$0]?.isEmpty == false }) { startWriting() }
            return
        }
        guard buffer.presentationTimeStamp >= startTime else { return }
        if type == .screen {
            advanceAudio(at: buffer.presentationTimeStamp)
            guard !closing, firstVideo == nil else { return }
            appendVideo(buffer)
        } else {
            appendAudio(buffer, type: type)
        }
    }

    private func appendAudio(_ buffer: CMSampleBuffer, type: SCStreamOutputType) {
        guard var track = audioTracks[type], track.input.isReadyForMoreMediaData else { return }
        let time = buffer.presentationTimeStamp
        // A delayed callback can arrive after this interval has been filled.
        if let silenceEnd = track.silenceEnd, time < silenceEnd { return }
        if time - track.end > Self.audioLag {
            guard fillSilence(in: &track, through: time) else { return }
            audioTracks[type] = track
            guard track.input.isReadyForMoreMediaData else { return }
        }
        do {
            let sample = try track.normalize(buffer)
            if let sample {
                guard track.input.append(sample) else { throw writer.error ?? WriterError.write }
                let duration = sample.duration.isNumeric && sample.duration > .zero
                    ? sample.duration
                    : CMTime(value: Int64(sample.numSamples), timescale: CMTimeScale(track.format.sampleRate))
                track.end = max(track.end, time + duration)
            }
            audioTracks[type] = track
        } catch {
            fail(error)
        }
    }

    private func startWriting() {
        guard !closing, startTime == nil, let firstVideo else { return }
        let start = firstVideo.presentationTimeStamp
        for type in audioTypes {
            let source = pendingAudio[type]?.first?.formatDescription
            guard let format = source.map(AVAudioFormat.init(cmAudioFormatDescription:))
                ?? AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: type == .audio ? 2 : 1)
            else { fail(WriterError.configuration); return }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: min(2, max(1, Int(format.channelCount))),
                AVEncoderBitRateKey: type == .audio ? 160_000 : 96_000,
            ], sourceFormatHint: source)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { fail(WriterError.configuration); return }
            writer.add(input)
            audioTracks[type] = AudioTrack(input: input, format: format, sourceFormat: source, end: start)
        }
        guard writer.status == .writing || writer.startWriting() else { fail(writer.error ?? WriterError.write); return }
        writer.startSession(atSourceTime: start)
        startTime = start
        appendFirstVideoWhenReady()
        for type in audioTypes {
            for buffer in pendingAudio.removeValue(forKey: type) ?? [] { append(buffer, type: type) }
        }
    }

    private func appendFirstVideoWhenReady() {
        guard !closing, let firstVideo else { return }
        guard writer.status == .writing else { fail(writer.error ?? WriterError.write); return }
        appendVideo(firstVideo)
        // A static display may send no more complete frames to prompt another attempt.
        if self.firstVideo != nil {
            queue.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in self?.appendFirstVideoWhenReady() }
        }
    }

    private func advanceAudio(at time: CMTime) {
        guard !audioTracks.isEmpty, let startTime,
              time - (audioCheckpoint ?? startTime) >= Self.heartbeat else { return }
        audioCheckpoint = time
        // Each enabled track must advance for AVAssetWriter to close its movie fragments.
        let limit = time - Self.audioLag
        for type in audioTypes {
            guard var track = audioTracks[type], track.end < limit else { continue }
            guard fillSilence(in: &track, through: limit) else { return }
            audioTracks[type] = track
        }
    }

    private func fillSilence(in track: inout AudioTrack, through time: CMTime) -> Bool {
        guard track.input.isReadyForMoreMediaData else { return true }
        let rate = CMTimeScale(track.format.sampleRate)
        let pending = (time - track.end).convertScale(rate, method: .roundTowardZero).value
        let count = min(Int64(rate) * 2, pending)
        guard count > 0 else { return true }
        guard let pcm = AVAudioPCMBuffer(pcmFormat: track.format, frameCapacity: AVAudioFrameCount(count)) else {
            fail(WriterError.write)
            return false
        }
        pcm.frameLength = AVAudioFrameCount(count)
        for channel in UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList) {
            if let data = channel.mData { memset(data, 0, Int(channel.mDataByteSize)) }
        }
        guard let sample = Self.makeAudioSample(pcm, at: track.end), track.input.append(sample) else {
            fail(writer.error ?? WriterError.write)
            return false
        }
        track.end = track.end + CMTime(value: count, timescale: rate)
        track.silenceEnd = track.end
        return true
    }

    private static func makeAudioSample(_ pcm: AVAudioPCMBuffer, at time: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(pcm.format.sampleRate)),
                                        presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var output: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
            makeDataReadyCallback: nil, refcon: nil, formatDescription: pcm.format.formatDescription,
            sampleCount: Int(pcm.frameLength), sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &output) == noErr, let output,
            CMSampleBufferSetDataBufferFromAudioBufferList(output, blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: pcm.audioBufferList) == noErr,
            CMSampleBufferSetDataReady(output) == noErr else { return nil }
        return output
    }

    private func appendVideo(_ buffer: CMSampleBuffer) {
        guard isVideoInputReady(videoInput) else { return }
        if let lastVideo, buffer.presentationTimeStamp <= lastVideo.presentationTimeStamp { return }
        guard videoInput.append(buffer) else { fail(writer.error ?? WriterError.write); return }
        let isFirstFrame = lastVideo == nil
        lastVideo = buffer
        if isFirstFrame {
            firstVideo = nil
            startHeartbeat()
            notify(.started)
        }
    }

    private func startHeartbeat() {
        guard let captureClock else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self, let lastVideo else { return }
            // ScreenCaptureKit can send only idle frames on a static desktop. Advance
            // the writer without encoding at full frame rate when nothing changes.
            let time = CMClockGetTime(captureClock) - CMTime(value: 1, timescale: 4)
            advanceAudio(at: time)
            if !closing, time - lastVideo.presentationTimeStamp >= Self.heartbeat {
                repeatLastFrame(at: time)
            }
        }
        heartbeatTimer = timer
        timer.resume()
    }

    private func repeatLastFrame(at time: CMTime) {
        guard let lastVideo else { return }
        var timing = CMSampleTimingInfo(duration: frameDuration, presentationTimeStamp: time,
                                        decodeTimeStamp: .invalid)
        var frame: CMSampleBuffer?
        if CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: lastVideo,
                                                 sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                                 sampleBufferOut: &frame) == noErr, let frame {
            appendVideo(frame)
        }
    }

    private func finishOnQueue(at time: CMTime?) {
        guard !closing else { return }
        startWriting()
        guard !closing else { return }
        guard let lastVideo, writer.status == .writing else {
            fail(writer.error ?? WriterError.noVideo)
            return
        }
        let lastTime = lastVideo.presentationTimeStamp
        let videoEnd = lastTime + frameDuration
        let lastAudioEnd = audioTracks.values.map(\.end).max()
        let end = max(videoEnd, time ?? lastAudioEnd ?? videoEnd)
        // A static desktop can go several seconds without a new screen frame.
        let finalFrameTime = end - frameDuration
        if finalFrameTime > videoEnd {
            repeatLastFrame(at: finalFrameTime)
            guard !closing else { return }
        }
        closing = true
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        self.lastVideo = nil
        writer.endSession(atSourceTime: end)
        videoInput.markAsFinished()
        for track in audioTracks.values { track.input.markAsFinished() }
        writer.finishWriting {
            self.queue.async {
                self.notify(.finished(self.writer.status == .completed ? nil : self.writer.error ?? WriterError.write))
            }
        }
    }

    private func fail(_ error: any Error) {
        guard !closing else { return }
        closing = true
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        firstVideo = nil
        lastVideo = nil
        pendingAudio.removeAll()
        if writer.status == .writing { writer.cancelWriting() }
        notify(.finished(error))
    }

    private func notify(_ event: Event) {
        Task { @MainActor [onEvent] in onEvent(event) }
    }

    private enum WriterError: Kap2DisplayError {
        case configuration, noVideo, write

        var localizationKey: String {
            switch self {
            case .configuration: "recording.error.config"
            case .noVideo: "recording.error.noFrames"
            case .write: "recording.error.write"
            }
        }
    }
}
