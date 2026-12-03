import Foundation
import Testing
@testable import Kap2Native

@MainActor
struct AgentAccessTests {
    @MainActor
    private final class AccessSetting {
        var allowed = false
    }

    @Test func checksAuthorizationAgainAfterRevocation() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recovery = RecordingRecovery(directory: directory)
        let record = try recovery.create(destination: directory.appending(path: "recording.mp4"),
                                         automation: .init(targetID: UUID(), durationSeconds: 3))
        let service = RecordingService(recovery: recovery, recordingsDirectory: directory) { _, _, _ in }
        let setting = AccessSetting()
        let agent = AgentControl(recordings: service, canStartRecording: { false },
                                 accessAllowed: { setting.allowed })
        let request = ControlRequest(command: .recording, id: record.id)

        let denied = await agent.handle(request)
        #expect(denied.error?.code == "AGENT_ACCESS_DISABLED")
        #expect(denied.recording == nil)

        setting.allowed = true
        let authorized = await agent.handle(request)
        #expect(authorized.error == nil)
        #expect(authorized.recording?.recordingID == record.id)
        #expect(authorized.recording?.state == "starting")

        setting.allowed = false
        let revoked = await agent.handle(request)
        #expect(revoked.error?.code == "AGENT_ACCESS_DISABLED")
        #expect(revoked.recording == nil)
    }
}
