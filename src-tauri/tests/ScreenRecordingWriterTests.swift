import AVFoundation
import os
import Testing
@testable import Kap2Native

@MainActor
struct ScreenRecordingWriterTests {
    @Test(arguments: [false, true])
    func startsWithOneFrameEvenWhenEncoderIsInitiallyBusy(microphone: Bool) async throws {
        let path = try #require(ProcessInfo.processInfo.environment["KAP2_TEST_MEDIA"])
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appending(path: "static.mp4")
        let asset = AVURLAsset(url: URL(filePath: path))
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let video = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        reader.add(video)
        let microphoneOutput: AVAssetReaderTrackOutput?
        if microphone {
            let audioTrack = try #require(try await asset.loadTracks(withMediaType: .audio).first)
            let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            reader.add(output)
            microphoneOutput = output
        } else {
            microphoneOutput = nil
        }
        try #require(reader.startReading())
        let frame = try #require(video.copyNextSampleBuffer())
        let image = try #require(frame.imageBuffer)
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
        let readinessChecks = OSAllocatedUnfairLock(initialState: 0)
        let (events, observer) = AsyncStream<ScreenRecordingWriter.Event>.makeStream()
        let writer = try ScreenRecordingWriter(url: destination, width: width, height: height,
            frameDuration: CMTime(value: 1, timescale: 30), prefersHEVC: false, systemAudio: false, microphone: microphone,
            isVideoInputReady: { input in
                let wasBusy = readinessChecks.withLock { count in
                    count += 1
                    return count == 1
                }
                return !wasBusy && input.isReadyForMoreMediaData
            }) { event in observer.yield(event) }
        try await writer.prepare()
        writer.queue.sync { writer.append(frame, type: .screen) }

        let deadline = Task {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            observer.finish()
        }
        defer { deadline.cancel(); observer.finish() }
        var iterator = events.makeAsyncIterator()
        let startup = await iterator.next(isolation: #isolation)
        guard case .started? = startup else {
            writer.finish(at: nil)
            Issue.record("The writer did not start after receiving its only complete frame.")
            return
        }
        if let microphoneOutput {
            // The first microphone callback arrives after the writer has already started.
            let sample = try #require(microphoneOutput.copyNextSampleBuffer())
            writer.queue.sync { writer.append(sample, type: .microphone) }
        }
        writer.finish(at: nil)
        #expect(readinessChecks.withLock { $0 } >= 2)
        guard case let .finished(error)? = await iterator.next(isolation: #isolation) else {
            Issue.record("The writer did not finish the one-frame recording.")
            return
        }
        #expect(error == nil)
        let saved = AVURLAsset(url: destination)
        let savedTrack = try #require(try await saved.loadTracks(withMediaType: .video).first)
        let decoder = try AVAssetReader(asset: saved)
        let decodedVideo = AVAssetReaderTrackOutput(track: savedTrack, outputSettings: video.outputSettings)
        decoder.add(decodedVideo)
        let audioTracks = try await saved.loadTracks(withMediaType: .audio)
        #expect(audioTracks.count == (microphone ? 1 : 0))
        let decodedAudio = audioTracks.first.map {
            AVAssetReaderTrackOutput(track: $0, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        }
        if let decodedAudio { decoder.add(decodedAudio) }
        try #require(decoder.startReading())
        let decoded = try #require(decodedVideo.copyNextSampleBuffer()?.imageBuffer)
        #expect(CVPixelBufferGetWidth(decoded) == width)
        #expect(CVPixelBufferGetHeight(decoded) == height)
        if let decodedAudio {
            let audio = try #require(decodedAudio.copyNextSampleBuffer())
            #expect(audio.numSamples > 0)
        }
    }
}
