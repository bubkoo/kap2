import AVFoundation
import Foundation
import Testing
@testable import Kap2Native

@MainActor
struct ExportServiceTests {
    @Test func lateCancellationKeepsPublishedFileSuccessful() async throws {
        let fixture = try #require(ProcessInfo.processInfo.environment["KAP2_TEST_MEDIA"])
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appending(path: "export.mp4")
        let task = Task {
            try await ExportService.complete(writing: {
                let published = try await VideoExport.mp4.write(source: URL(filePath: fixture), destination: destination,
                    range: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)))
                withUnsafeCurrentTask { $0?.cancel() }
                return published
            }, delivering: nil)
        }

        let output = try await task.value
        #expect(output.file == destination)
        #expect(task.isCancelled)
        let duration = try await AVURLAsset(url: destination).load(.duration)
        #expect(abs(duration.seconds - 1) < 0.05)
    }

    @Test func canceledShareCannotCompleteWhenDeliveryReturns() async {
        let file = URL.temporaryDirectory.appending(path: "export.mp4")
        let task = Task {
            try await ExportService.complete(writing: { file }, delivering: { deliveredFile in
                #expect(deliveredFile == file)
                withUnsafeCurrentTask { $0?.cancel() }
                return .init("export.pluginCompleted", ["name": "Test"])
            })
        }

        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func cancellationAfterWritingDoesNotDeliverTheExport() async {
        var delivered = false
        let file = URL.temporaryDirectory.appending(path: "export.mp4")
        let task = Task {
            try await ExportService.complete(writing: {
                withUnsafeCurrentTask { $0?.cancel() }
                return file
            }, delivering: { _ in
                delivered = true
                return nil
            })
        }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!delivered)
    }

    @Test func desktopUsesNumberedPublicationInResultAndSavedHistory() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let exports = ExportService(history: fixture.history)
        let agent = AgentExports(exports: exports, library: fixture.library)
        let id = UUID()
        let destination = fixture.directory.appending(path: "recording.mp4")
        let expected = fixture.directory.appending(path: "recording 2.mp4")
        let existing = Data("existing export".utf8)
        try existing.write(to: destination)
        let request = DesktopExport(source: fixture.source, format: .mp4,
                                    range: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)),
                                    size: ExportSize(width: 480, height: 270), fps: 30,
                                    loops: false, lossyGIF: false, muteAudio: false,
                                    destination: .disk, editPlugin: nil)
        var observedFile: URL?
        var progressReports = 0
        let task = exports.start(request.job(id: id, to: destination, collisions: .number),
            onProgress: { detail, _ in
                #expect(fixture.history.entries.first?.detail == detail)
                progressReports += 1
            }, onFinish: { outcome in
                if case .completed(let output) = outcome { observedFile = output.file }
            }) { job, progress in
                try await request.run(job, application: nil, progress: progress)
            }
        // The Agent adapter may only cancel Agent-owned jobs.
        agent.cancel(id)
        await task.value

        #expect(progressReports > 0)
        #expect(observedFile == expected)
        let saved = try #require(ExportHistory(file: fixture.historyFile).entries.first)
        #expect(saved.output == expected && saved.status == .completed)
        #expect(try Data(contentsOf: destination) == existing)
        try await fixture.verifyVideo(expected, seconds: 1)
    }

    @Test func historyCanCancelEncodingBeforePublication() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let exports = ExportService(history: fixture.history)
        let id = UUID()
        let destination = fixture.directory.appending(path: "export.mp4")
        let job = ExportService.Job(id: id, source: fixture.source, destination: destination, format: .mp4)
        let task = exports.start(job, onProgress: { _, _ in fixture.history.cancel(id) }) { job, progress in
            let file = try await job.write(source: job.source,
                range: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)), reporting: progress)
            return .init(file: file)
        }
        await task.value

        let saved = try #require(ExportHistory(file: fixture.historyFile).entries.first)
        #expect(saved.status == .canceled)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func agentKeepsItsPathsCollisionAndCancellationContract() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let recovery = RecordingRecovery(directory: fixture.directory.appending(path: "Recovery", directoryHint: .isDirectory))
        let recording = try recovery.create(destination: fixture.directory.appending(path: "recording.mp4"),
                                             automation: .init(targetID: UUID(), durationSeconds: 8))
        let part = try recovery.beginPart(recording.id)
        try FileManager.default.copyItem(at: fixture.source, to: part)
        try recovery.finishPart(recording.id, url: part)
        try await recovery.save(recording.id).value
        let published = try #require(recovery.records[recording.id]?.output?.url)
        let assetID = try fixture.library.register(published).id
        try recovery.acknowledgeHistory(recording.id, assetID: assetID)
        let recordings = RecordingService(recovery: recovery, recordingsDirectory: fixture.directory) { _, _, _ in
            Issue.record("Export should not start a recording.")
        }
        let agent = AgentExports(exports: ExportService(history: fixture.history), library: fixture.library)
        let options = ControlExportOptions(assetID: assetID, format: .mp4, startMS: 1000, endMS: 3000)
        let id = UUID()
        let initial = try agent.start(id, options: options, recordings: recordings)
        #expect(initial.state == "exporting" && initial.path == nil && initial.issue == nil)
        #expect(try agent.start(id, options: options, recordings: recordings).jobID == id)
        let completed = try await terminalState(id, agent: agent)
        #expect(completed.state == "completed" && completed.issue == nil)
        let file = URL(filePath: try #require(completed.path))
        #expect(file == fixture.destination(id))
        #expect(ExportHistory(file: fixture.historyFile).entries.first?.output == file)
        try await fixture.verifyVideo(file, seconds: 2)

        let collisionID = UUID()
        let existing = Data("keep existing file".utf8)
        try existing.write(to: fixture.destination(collisionID))
        _ = try agent.start(collisionID, options: options, recordings: recordings)
        let collision = try await terminalState(collisionID, agent: agent)
        #expect(collision.state == "failed" && collision.errorCode == "DESTINATION_EXISTS" && collision.path == nil)
        #expect(try Data(contentsOf: fixture.destination(collisionID)) == existing)

        let canceledID = UUID()
        _ = try agent.start(canceledID, options: options, recordings: recordings)
        agent.cancel(canceledID)
        let canceled = try await terminalState(canceledID, agent: agent)
        #expect(canceled.state == "canceled" && canceled.path == nil && canceled.issue == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.destination(canceledID).path))
    }

    private func terminalState(_ id: UUID, agent: AgentExports) async throws -> ControlExport {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline {
            let state = try agent.status(id)
            if state.state != "exporting" { return state }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ControlFailure("TEST_TIMEOUT", "Export failed to settle.")
    }

    @MainActor
    private struct Fixture {
        let directory: URL
        let source: URL
        let history: ExportHistory
        let library: RecordingLibrary
        var historyFile: URL { directory.appending(path: "exports.json") }

        init() throws {
            let file = try #require(ProcessInfo.processInfo.environment["KAP2_TEST_MEDIA"])
            source = URL(filePath: file)
            directory = URL.temporaryDirectory.appending(path: "kap2-export-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            history = ExportHistory(file: directory.appending(path: "exports.json"))
            library = RecordingLibrary(file: directory.appending(path: "recordings.json"))
        }

        func destination(_ id: UUID) -> URL {
            directory.appending(path: "Exports/Kap2-\(id.uuidString).mp4")
        }

        func verifyVideo(_ file: URL, seconds: Double) async throws {
            let asset = AVURLAsset(url: file)
            let duration = try await asset.load(.duration)
            #expect(abs(duration.seconds - seconds) < 0.05)
            let frame = try await AVAssetImageGenerator(asset: asset).image(at: .zero).image
            #expect(frame.width > 0)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }
}
