import Foundation
import Testing
@testable import Kap2Native

@MainActor
struct RecordingAudioTests {
    @Test func permissionFallbackAppliesToOneRecording() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(file: directory.appending(path: "settings.json"))
        let input: AudioSources = [.system, .microphone]
        try store.update { $0.audioSources = input.rawValue }
        let withoutMicrophone = await Recorder.audioForScreenCapture(AudioSources(rawValue: store.current.audioSources),
            authorizeMicrophone: { false }, continueWithoutMicrophone: { true })
        #expect(withoutMicrophone == [.system])
        #expect(store.current.audioSources == input.rawValue)

        let afterAuthorization = await Recorder.audioForScreenCapture(AudioSources(rawValue: store.current.audioSources),
            authorizeMicrophone: { true }, continueWithoutMicrophone: {
                Issue.record("The microphone is available for this recording.")
                return false
            })
        #expect(afterAuthorization == input)
    }

    @Test func decliningTheFallbackStopsCapture() async {
        let result = await Recorder.audioForScreenCapture([.microphone], authorizeMicrophone: { false },
                                                         continueWithoutMicrophone: { false })
        #expect(result == nil)
    }

    @Test func screenCaptureResolvesThePreferredOrDefaultMicrophone() throws {
        let selected = try MediaInputs.screenMicrophoneID(preferred: "usb", availableIDs: ["usb"], systemDefaultID: nil)
        #expect(selected == "usb")
        let fallback = try MediaInputs.screenMicrophoneID(preferred: "usb", availableIDs: ["built-in"], systemDefaultID: "built-in")
        #expect(fallback == "built-in")
        let systemDefault = try MediaInputs.screenMicrophoneID(preferred: nil, availableIDs: ["built-in"], systemDefaultID: "built-in")
        #expect(systemDefault == "built-in")
    }

    @Test func screenCaptureReportsWhenNeitherMicrophoneIsAvailable() {
        #expect(throws: MediaCaptureError.self) {
            try MediaInputs.screenMicrophoneID(preferred: "usb", availableIDs: [], systemDefaultID: nil)
        }
    }
}
