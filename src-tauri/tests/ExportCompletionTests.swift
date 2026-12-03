import AVFoundation
import Foundation
import Testing
@testable import Kap2Native

@MainActor
struct ExportCompletionTests {
    @Test func lateCancellationKeepsPublishedFileSuccessful() async throws {
        let fixture = try #require(ProcessInfo.processInfo.environment["KAP2_TEST_MEDIA"])
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appending(path: "export.mp4")
        let task = Task {
            try await Editor.completeExport(writing: {
                try await VideoExport.mp4.write(source: URL(filePath: fixture), destination: destination,
                    range: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)))
                withUnsafeCurrentTask { $0?.cancel() }
            }, delivering: nil)
        }

        _ = try await task.value
        #expect(task.isCancelled)
        let duration = try await AVURLAsset(url: destination).load(.duration)
        #expect(abs(duration.seconds - 1) < 0.05)
    }

    @Test func canceledShareCannotCompleteWhenDeliveryReturns() async {
        let task = Task {
            try await Editor.completeExport(writing: {}, delivering: {
                withUnsafeCurrentTask { $0?.cancel() }
                return .init("export.pluginCompleted", ["name": "Test"])
            })
        }

        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func cancellationAfterWritingDoesNotDeliverTheExport() async {
        var delivered = false
        let task = Task {
            try await Editor.completeExport(writing: {
                withUnsafeCurrentTask { $0?.cancel() }
            }, delivering: {
                delivered = true
                return nil
            })
        }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!delivered)
    }
}
