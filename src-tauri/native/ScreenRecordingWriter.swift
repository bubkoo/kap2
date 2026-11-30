import AVFoundation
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
    private let audioTypes: [SCStreamOutputType]
    private let frameDuration: CMTime
    private let onEvent: @MainActor @Sendable (Event) -> Void

    private var audioInputs: [SCStreamOutputType: AVAssetWriterInput] = [:]
    private var pendingAudio: [SCStreamOutputType: [CMSampleBuffer]] = [:]
    private var firstVideo: CMSampleBuffer?
    private var lastVideo: CMSampleBuffer?
    private var startTime: CMTime?
    private var lastAudioEnd: CMTime?
    private var captureClock: CMClock?
    private var stillFrameTimer: DispatchSourceTimer?
    private var closing = false

    init(url: URL, width: Int, height: Int, frameDuration: CMTime, prefersHEVC: Bool,
         systemAudio: Bool, microphone: Bool, onEvent: @escaping @MainActor @Sendable (Event) -> Void) throws {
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
            appendVideo(buffer)
        } else if let input = audioInputs[type], input.isReadyForMoreMediaData {
            if input.append(buffer) {
                let end = buffer.presentationTimeStamp + buffer.duration
                if end.isNumeric { lastAudioEnd = max(lastAudioEnd ?? end, end) }
            } else {
                fail(writer.error ?? WriterError.write)
            }
        }
    }

    private func startWriting() {
        guard !closing, startTime == nil, let firstVideo else { return }
        for type in audioTypes {
            let source = pendingAudio[type]?.first?.formatDescription
            let format = source.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format?.mSampleRate ?? 48_000,
                AVNumberOfChannelsKey: format.map { min(2, max(1, Int($0.mChannelsPerFrame))) } ?? (type == .audio ? 2 : 1),
                AVEncoderBitRateKey: type == .audio ? 160_000 : 96_000,
            ], sourceFormatHint: source)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { fail(WriterError.configuration); return }
            writer.add(input)
            audioInputs[type] = input
        }
        guard writer.status == .writing || writer.startWriting() else { fail(writer.error ?? WriterError.write); return }
        let start = firstVideo.presentationTimeStamp
        writer.startSession(atSourceTime: start)
        startTime = start
        self.firstVideo = nil
        appendVideo(firstVideo)
        for type in audioTypes {
            for buffer in pendingAudio.removeValue(forKey: type) ?? [] { append(buffer, type: type) }
        }
    }

    private func appendVideo(_ buffer: CMSampleBuffer) {
        guard videoInput.isReadyForMoreMediaData else { return }
        if let lastVideo, buffer.presentationTimeStamp <= lastVideo.presentationTimeStamp { return }
        guard videoInput.append(buffer) else { fail(writer.error ?? WriterError.write); return }
        let isFirstFrame = lastVideo == nil
        lastVideo = buffer
        if isFirstFrame {
            startStillFrameTimer()
            notify(.started)
        }
    }

    private func startStillFrameTimer() {
        guard let captureClock else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self, let lastVideo else { return }
            // ScreenCaptureKit can send only idle frames on a static desktop. Advance
            // the writer without encoding at full frame rate when nothing changes.
            let time = CMClockGetTime(captureClock) - CMTime(value: 1, timescale: 4)
            if time - lastVideo.presentationTimeStamp >= CMTime(value: 1, timescale: 1) {
                repeatLastFrame(at: time)
            }
        }
        stillFrameTimer = timer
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
        let end = max(videoEnd, time ?? lastAudioEnd ?? videoEnd)
        // A static desktop can go several seconds without a new screen frame.
        let finalFrameTime = end - frameDuration
        if finalFrameTime > videoEnd {
            repeatLastFrame(at: finalFrameTime)
            guard !closing else { return }
        }
        closing = true
        stillFrameTimer?.cancel()
        stillFrameTimer = nil
        self.lastVideo = nil
        writer.endSession(atSourceTime: end)
        videoInput.markAsFinished()
        for input in audioInputs.values { input.markAsFinished() }
        writer.finishWriting {
            self.queue.async {
                self.notify(.finished(self.writer.status == .completed ? nil : self.writer.error ?? WriterError.write))
            }
        }
    }

    private func fail(_ error: any Error) {
        guard !closing else { return }
        closing = true
        stillFrameTimer?.cancel()
        stillFrameTimer = nil
        firstVideo = nil
        lastVideo = nil
        pendingAudio.removeAll()
        if writer.status == .writing { writer.cancelWriting() }
        notify(.finished(error))
    }

    private func notify(_ event: Event) {
        Task { @MainActor [onEvent] in onEvent(event) }
    }

    private enum WriterError: LocalizedError {
        case configuration, noVideo, write

        var errorDescription: String? {
            switch self {
            case .configuration: "Could not configure this screen recording."
            case .noVideo: "The screen recorder did not receive any video frames."
            case .write: "Could not write the screen recording."
            }
        }
    }
}
