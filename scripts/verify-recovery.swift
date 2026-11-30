import AppKit
import AVFoundation
import Darwin
import ScreenCaptureKit

actor SaveGate {
    private var open = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        if open { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { open = true; continuation?.resume(); continuation = nil }
}

@main struct VerifyRecovery {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        let mode = args[1]
        let root = URL(filePath: args[2], directoryHint: .isDirectory)
        let first = URL(filePath: args[3])
        let second = URL(filePath: args[4])
        let files = FileManager.default
        func check(_ value: Bool, file: StaticString = #file, line: UInt = #line) {
            precondition(value, file: file, line: line)
        }
        func add(_ store: RecordingRecovery, _ id: UUID, _ source: URL?, finished: Bool) throws -> URL {
            let url = try store.beginPart(id, format: source?.pathExtension == "mov" ? .mov : .mp4)
            if let source { try files.copyItem(at: source, to: url) }
            if finished {
                try store.finishPart(id, url: url)
                return store.records[id]!.parts.last!.readableURL(in: store.folder(id))
            }
            return url
        }
        func seed(_ directory: String, target: String, count: Int = 1) throws -> (RecordingRecovery, UUID) {
            let store = RecordingRecovery(directory: root.appending(path: directory))
            let record = try store.create(destination: root.appending(path: target))
            for index in 0..<count { _ = try add(store, record.id, index == 0 ? first : second, finished: true) }
            return (store, record.id)
        }
        if mode == "fragmented" || mode == "fragmented-late-audio" {
            let store = RecordingRecovery(directory: root.appending(path: mode))
            let record = try store.create(destination: root.appending(path: "recovered-\(mode).mp4"), capturing: true)
            let part = try store.beginPart(record.id, fragmented: true)
            try store.setPhase(record.id, .recording)
            let writer = try ScreenRecordingWriter(url: part, width: 320, height: 180,
                frameDuration: CMTime(value: 1, timescale: 30), prefersHEVC: false,
                systemAudio: true, microphone: true) { _ in }
            let systemAudioGap: Range<Double> = mode == "fragmented" ? 6..<27 : (-Double.infinity)..<14
            try await appendFixture(first, to: writer, systemAudioGap: systemAudioGap)
            // Leave the writer open while the parent terminates this capture process.
            withExtendedLifetime(writer) {
                print("READY \(record.id)")
                fflush(nil)
                while true { sleep(1) }
            }
        }
        if mode == "saving" {
            let store = RecordingRecovery(directory: root.appending(path: mode), writer: { urls, staging, _ in
                try FileManager.default.copyItem(at: urls[0], to: staging)
                print("READY saving")
                fflush(nil)
                while true { try await Task.sleep(for: .seconds(60)) }
            })
            let id = try store.create(destination: root.appending(path: "saving.mp4")).id
            _ = try add(store, id, first, finished: true)
            _ = try add(store, id, second, finished: true)
            await (try store.save(id)).value
            return
        }
        if mode == "seed" || mode == "publish" {
            let (store, id) = try seed(mode, target: "\(mode).mp4", count: 2)
            if mode == "seed" {
                _ = try add(store, id, first, finished: false)
                try store.setPhase(id, .recording)
                // Simulate a crash after the terminal-callback rename, before JSON is updated.
                var record = store.records[id]!
                record.parts[1].finished = false
                try JSONEncoder().encode(record).write(to: store.folder(id).appending(path: "session.json"), options: .atomic)
            } else {
                var record = store.records[id]!
                let attemptID = UUID()
                let staging = root.appending(path: ".publish-\(attemptID).mp4")
                try await RecordingJoin.write(record.parts.map { $0.readableURL(in: store.folder(id)) }, to: staging)
                record.phase = .saving
                record.attempt = .init(id: attemptID, destination: record.destination, staging: staging,
                    stamp: try RecoveryFileStamp(staging), included: record.parts.map(\.name))
                try JSONEncoder().encode(record).write(to: store.folder(id).appending(path: "session.json"), options: .atomic)
                check(renamex_np(staging.path, record.destination.path, UInt32(RENAME_EXCL)) == 0)
            }
            print("READY \(id)")
            fflush(nil)
            while true { try await Task.sleep(for: .seconds(60)) }
        }
        guard mode == "verify" else { return }

        for mode in ["fragmented", "fragmented-late-audio"] {
            let fragments = RecordingRecovery(directory: root.appending(path: mode))
            let partial = fragments.pending.first!
            check(partial.phase == .interrupted && partial.completedCount == 0 && partial.hasRecoveryCandidates)
            let partialSource = partial.parts[0].readableURL(in: fragments.folder(partial.id))
            let partialStamp = try RecoveryFileStamp(partialSource)
            await (try fragments.save(partial.id)).value
            check(fragments.records[partial.id]?.phase == .saved)
            check(fragments.records[partial.id]?.issue?.contains("Recovered playable fragments") == true)
            check(try RecoveryFileStamp(partialSource) == partialStamp)
            check(try RecoveryFileStamp(partial.destination) != partialStamp)
        }

        let crashed = RecordingRecovery(directory: root.appending(path: "seed"))
        let interrupted = crashed.pending.first!
        check(interrupted.phase == .interrupted && interrupted.completedCount == 2 && interrupted.unfinishedCount == 1)
        check(interrupted.parts[1].name == "part-2.mov")
        let tail = crashed.folder(interrupted.id).appending(path: "part-3.mp4")
        let tailBytes = try Data(contentsOf: tail)
        await (try crashed.save(interrupted.id)).value
        check(crashed.records[interrupted.id]?.output != nil)
        check(try Data(contentsOf: tail) == tailBytes)
        check(!files.fileExists(atPath: crashed.folder(interrupted.id).appending(path: "completed-part-1.mp4").path))
        let output = crashed.records[interrupted.id]!.output!
        await (try crashed.save(interrupted.id)).value
        check(try RecoveryFileStamp(output.url) == output.stamp)

        let published = RecordingRecovery(directory: root.appending(path: "publish"))
        check(published.pendingHistory.count == 1)
        check(published.pending.isEmpty)
        check(published.records.values.first?.phase == .saved)
        try published.acknowledgeHistory(published.pendingHistory[0].id)
        let publishedAgain = RecordingRecovery(directory: root.appending(path: "publish"))
        check(publishedAgain.pendingHistory.isEmpty && publishedAgain.pending.isEmpty)

        let killedSave = RecordingRecovery(directory: root.appending(path: "saving"))
        let interruptedSave = killedSave.pending.first!
        check(interruptedSave.phase == .interrupted && interruptedSave.completedCount == 2)
        check(interruptedSave.attempt?.stamp == nil)
        check(!files.fileExists(atPath: interruptedSave.destination.path))
        await (try killedSave.save(interruptedSave.id)).value
        check(killedSave.records[interruptedSave.id]?.phase == .saved)

        let (collision, collisionID) = try seed("collision", target: "existing.mp4")
        let protected = Data("Existing user video must not be overwritten".utf8)
        try protected.write(to: root.appending(path: "existing.mp4"))
        let original = collision.folder(collisionID).appending(path: "completed-part-1.mp4")
        let originalStamp = try RecoveryFileStamp(original)
        await (try collision.save(collisionID)).value
        check(collision.records[collisionID]?.phase == .failed)
        check(try RecoveryFileStamp(original) == originalStamp)
        check(try Data(contentsOf: root.appending(path: "existing.mp4")) == protected)
        await (try collision.save(collisionID, to: root.appending(path: "retried.mp4"))).value
        check(collision.records[collisionID]?.phase == .saved)
        check(try Data(contentsOf: root.appending(path: "existing.mp4")) == protected)

        let (missingDirectory, missingDirectoryID) = try seed("write-error", target: "missing/retried-write.mp4")
        let primarySource = missingDirectory.folder(missingDirectoryID).appending(path: "completed-part-1.mp4")
        let beforeError = try RecoveryFileStamp(primarySource)
        await (try missingDirectory.save(missingDirectoryID)).value
        check(missingDirectory.records[missingDirectoryID]?.phase == .failed)
        check(try RecoveryFileStamp(primarySource) == beforeError)
        try files.createDirectory(at: root.appending(path: "missing"), withIntermediateDirectories: false)
        await (try missingDirectory.save(missingDirectoryID)).value
        check(missingDirectory.records[missingDirectoryID]?.phase == .saved)

        let raceTarget = root.appending(path: "late-collision.mp4")
        let lateCollision = RecordingRecovery(directory: root.appending(path: "race"), writer: { urls, staging, _ in
            try FileManager.default.copyItem(at: urls[0], to: staging)
            try protected.write(to: raceTarget, options: .withoutOverwriting)
        })
        let raceID = try lateCollision.create(destination: raceTarget).id
        let raceSource = try add(lateCollision, raceID, first, finished: true)
        await (try lateCollision.save(raceID)).value
        check(lateCollision.records[raceID]?.phase == .failed)
        check(try Data(contentsOf: raceTarget) == protected && files.fileExists(atPath: raceSource.path))

        let (damaged, damagedID) = try seed("damaged", target: "partial.mp4")
        let bad = try add(damaged, damagedID, nil, finished: true)
        try Data("damaged MP4".utf8).write(to: bad)
        _ = try add(damaged, damagedID, nil, finished: true)
        let unfinished = try add(damaged, damagedID, first, finished: false)
        await (try damaged.save(damagedID)).value
        check(damaged.records[damagedID]?.phase == .saved)
        check(damaged.records[damagedID]?.issue?.contains("part-2.mp4") == true)
        check(damaged.records[damagedID]?.issue?.contains("part-3.mp4") == true)
        check(files.fileExists(atPath: unfinished.path) && files.fileExists(atPath: bad.path))

        let empty = RecordingRecovery(directory: root.appending(path: "unfinished"))
        let emptyID = try empty.create(destination: root.appending(path: "must-not-exist.mp4")).id
        let active = try add(empty, emptyID, first, finished: false)
        let activeBytes = try Data(contentsOf: active)
        await (try empty.save(emptyID)).value
        check(empty.records[emptyID]?.phase == .failed)
        check(!files.fileExists(atPath: root.appending(path: "must-not-exist.mp4").path))
        check(try Data(contentsOf: active) == activeBytes)

        let gate = SaveGate()
        let delayed = RecordingRecovery(directory: root.appending(path: "delayed"), stallAfter: .milliseconds(120), writer: { sources, target, _ in
            try FileManager.default.copyItem(at: sources[0], to: target)
            await gate.wait() // Deliberately ignores cancellation, like a late framework callback.
        })
        let delayedID = try delayed.create(destination: root.appending(path: "delayed.mp4")).id
        let kept = try add(delayed, delayedID, first, finished: true)
        let liveTail = try add(delayed, delayedID, first, finished: false)
        let openWriter = try FileHandle(forWritingTo: liveTail)
        let appendedBytes = Data("still writing".utf8)
        let originalTail = try Data(contentsOf: liveTail)
        let competingStore = RecordingRecovery(directory: delayed.directory)
        let delayedJob = try delayed.save(delayedID)
        try await Task.sleep(for: .milliseconds(300))
        check(delayed.stalled.contains(delayedID) && delayed.isSaving)
        try openWriter.seekToEnd()
        try openWriter.write(contentsOf: appendedBytes)
        delayed.cancel(delayedID)
        do { _ = try delayed.save(delayedID); preconditionFailure("Overlapping save was accepted") }
        catch RecoveryError.busy {}
        do { _ = try competingStore.save(delayedID); preconditionFailure("A second process could save concurrently") }
        catch RecoveryError.inUse {}
        await gate.release()
        await delayedJob.value
        check(delayed.records[delayedID]?.phase == .failed && !delayed.isSaving)
        check(files.fileExists(atPath: kept.path))
        check(!files.fileExists(atPath: root.appending(path: "delayed.mp4").path))
        await (try delayed.save(delayedID)).value
        try openWriter.close()
        check(delayed.records[delayedID]?.phase == .saved && delayed.stalled.isEmpty)
        check(try Data(contentsOf: liveTail) == originalTail + appendedBytes)
        let delayedOutput = try RecoveryFileStamp(root.appending(path: "delayed.mp4"))
        await (try competingStore.save(delayedID)).value
        check(try RecoveryFileStamp(root.appending(path: "delayed.mp4")) == delayedOutput)

        let changing = RecordingRecovery(directory: root.appending(path: "changing"), writer: { sources, target, _ in
            try FileManager.default.copyItem(at: sources[0], to: target)
            try Data("unexpected writer changed the source".utf8).write(to: sources[0])
        })
        let changedID = try changing.create(destination: root.appending(path: "changed.mp4")).id
        _ = try add(changing, changedID, first, finished: true)
        await (try changing.save(changedID)).value
        check(changing.records[changedID]?.phase == .failed)
        check(!files.fileExists(atPath: root.appending(path: "changed.mp4").path))

        let corruptID = UUID()
        let corrupt = root.appending(path: "corrupt/\(corruptID)")
        try files.createDirectory(at: corrupt, withIntermediateDirectories: true)
        let broken = Data("invalid recovery manifest".utf8)
        try broken.write(to: corrupt.appending(path: "session.json"))
        let invalid = RecordingRecovery(directory: root.appending(path: "corrupt"))
        check(invalid.loadIssues.count == 1)
        check(try Data(contentsOf: corrupt.appending(path: "session.json")) == broken)

        var completion = CaptureCompletion()
        completion.outputPending = true
        completion.streamStopped = true
        check(!completion.claim()) // Still waiting after the stop timeout.
        completion.outputPending = false // Late terminal callback.
        check(completion.claim() && !completion.claim())
        var reversed = CaptureCompletion()
        check(!reversed.claim())
        reversed.streamStopped = true
        check(reversed.claim() && !reversed.claim())
        print("PASS capture and save interruption, publication reconciliation, retry, no overwrite, damaged/missing/active inputs, delayed cancellation, late completion, source changes, corrupt logs")
    }

    private static func appendFixture(_ url: URL, to writer: ScreenRecordingWriter,
                                      systemAudioGap: Range<Double>) async throws {
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video).first!
        let audio = try await asset.loadTracks(withMediaType: .audio)
        precondition(audio.count == 2)
        let reader = try AVAssetReader(asset: asset)
        let videoOutput = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        let outputs = [videoOutput] + audio.map {
            AVAssetReaderTrackOutput(track: $0, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        }
        let types: [SCStreamOutputType] = [.screen, .audio, .microphone]
        for output in outputs {
            output.alwaysCopiesSampleData = false
            reader.add(output)
        }
        precondition(reader.startReading())
        var samples = outputs.map { $0.copyNextSampleBuffer() }
        while let index = samples.indices.filter({ samples[$0] != nil }).min(by: {
            samples[$0]!.presentationTimeStamp < samples[$1]!.presentationTimeStamp
        }), let sample = samples[index] {
            let time = sample.presentationTimeStamp.seconds
            // A stopped system audio source can leave other tracks producing data.
            if types[index] != .audio || !systemAudioGap.contains(time) {
                writer.queue.sync { writer.append(sample, type: types[index]) }
            }
            samples[index] = outputs[index].copyNextSampleBuffer()
            try await Task.sleep(for: .milliseconds(2))
        }
        precondition(reader.status == .completed)
        try await Task.sleep(for: .milliseconds(500))
    }
}
