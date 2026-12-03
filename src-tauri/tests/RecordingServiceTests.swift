import Darwin
import Foundation
import Testing
@testable import Kap2Native

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct RecordingServiceTests {
    private let source = RecordingSource.screen(.window(.init(id: 1, owner: 1, title: nil)), [])

    @Test func stopWaitsForWriterAndPublishesRecording() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let settled = fixture.settlements()
        let id = try fixture.service.start(source)
        let capture = try await fixture.nextCapture()
        #expect(fixture.service.active?.phase == .starting)
        fixture.service.outputStarted(id, capture.segment)
        #expect(fixture.service.active?.phase == .recording)

        fixture.service.stop(id)
        #expect(fixture.service.active?.phase == .stopping)
        #expect(fixture.recovery.activeCaptureID == id)
        fixture.service.outputFinished(id, capture.segment)
        var results = settled.makeAsyncIterator()
        let result = try #require(await results.next(isolation: #isolation)).get()
        #expect(result == fixture.recovery.records[id]?.destination)
        #expect(fixture.recovery.records[id]?.phase == .saved)
        #expect(fixture.service.active == nil)
        #expect(try Data(contentsOf: result) == fixture.media)
    }

    @Test func discardAndIgnoreCallbacksFromOldRecording() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let first = try fixture.service.start(source)
        let capture = try await fixture.nextCapture()
        fixture.service.outputStarted(first, capture.segment)
        fixture.service.discard(first)
        #expect(fixture.service.active?.phase == .stopping)
        fixture.service.outputFinished(first, capture.segment)
        #expect(fixture.service.active == nil)
        #expect(fixture.recovery.records[first] == nil)

        let second = try fixture.service.start(source)
        let next = try await fixture.nextCapture()
        fixture.service.outputStarted(first, capture.segment)
        fixture.service.outputFinished(first, capture.segment, error: POSIXError(.EIO))
        #expect(fixture.service.active?.id == second)
        #expect(fixture.service.active?.phase == .starting)
        fixture.service.captureFailed(second, next.segment, POSIXError(.EIO))
        #expect(fixture.service.active == nil)
    }

    @Test func writeFailurePreservesRecoveryAndAllowsAnotherRecording() async throws {
        let fixture = try Fixture(failSave: true)
        defer { fixture.cleanup() }
        let settled = fixture.settlements()
        let existing = fixture.directory.appending(path: "existing.mp4")
        let previous = Data("existing recording".utf8)
        try previous.write(to: existing)
        let id = try fixture.service.start(source)
        let capture = try await fixture.nextCapture()
        fixture.service.outputStarted(id, capture.segment)
        fixture.service.stop(id)
        fixture.service.outputFinished(id, capture.segment)
        var results = settled.makeAsyncIterator()
        let result = try #require(await results.next(isolation: #isolation))
        #expect(throws: POSIXError(.ENOSPC)) { try result.get() }
        let record = try #require(fixture.recovery.records[id])
        #expect(fixture.recovery.canRecover(record))
        #expect(!FileManager.default.fileExists(atPath: record.destination.path))
        #expect(try Data(contentsOf: existing) == previous)

        let second = try fixture.service.start(source)
        let next = try await fixture.nextCapture()
        fixture.service.outputStarted(second, next.segment)
        #expect(fixture.service.active?.phase == .recording)
        fixture.service.captureFailed(second, next.segment, POSIXError(.EIO))
        #expect(fixture.service.active == nil)
    }
}

@MainActor
private final class Fixture {
    struct Capture {
        let segment: UUID
    }

    let directory: URL
    let recovery: RecordingRecovery
    let service: RecordingService
    let media: Data
    private var next: AsyncStream<Capture>.Iterator

    init(failSave: Bool = false) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let (captures, started) = AsyncStream<Capture>.makeStream()
        let fixturePath = try #require(ProcessInfo.processInfo.environment["KAP2_TEST_MEDIA"])
        let fixtureURL = URL(fileURLWithPath: fixturePath)
        let media = try Data(contentsOf: fixtureURL)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let recovery = RecordingRecovery(directory: directory.appending(path: "recovery")) { sources, output, _ in
            if failSave { throw POSIXError(.ENOSPC) }
            guard let source = sources.first else { throw POSIXError(.ENOENT) }
            try FileManager.default.copyItem(at: source, to: output)
        }
        self.directory = directory
        self.recovery = recovery
        self.media = media
        self.next = captures.makeAsyncIterator()
        service = RecordingService(recovery: recovery, recordingsDirectory: directory) { _, segment, url in
            try media.write(to: url)
            started.yield(Capture(segment: segment))
        }
    }

    func nextCapture() async throws -> Capture {
        var iterator = next
        let capture = await iterator.next(isolation: #isolation)
        next = iterator
        return try #require(capture)
    }

    func settlements() -> AsyncStream<Result<URL, any Error>> {
        let (stream, finished) = AsyncStream<Result<URL, any Error>>.makeStream()
        recovery.onSettled = { _, result in
            finished.yield(result)
            finished.finish()
        }
        return stream
    }

    func cleanup() { try? FileManager.default.removeItem(at: directory) }
}
