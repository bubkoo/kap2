import Foundation
import Testing
@testable import Kap2Native

struct SettingsTests {
    @Test func newInstallationWritesTheVersionedDefaults() throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        let store = fixture.open()
        #expect(store.current == Kap2Settings())

        try store.update { _ in }
        let data = try Data(contentsOf: fixture.file)
        let document = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(document["schemaVersion"] as? Int == 2)
        #expect(try SettingsSchema.decode(data).settings == Kap2Settings())
        let mode = try FileManager.default.attributesOfItem(atPath: fixture.file.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }

    @Test func upgradesVersionOneWithAnUnassignedPauseShortcut() throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        let expected = Kap2Settings(appearance: .dark, shortcut: RecordingShortcut(code: "KeyK", command: true),
                                    recordingCountdown: false, captureFPS: 60, exportFolderPath: "/tmp/kap2-exports")
        let current = try SettingsSchema.encode(expected)
        var versionOne = try #require(JSONSerialization.jsonObject(with: current) as? [String: Any])
        versionOne["schemaVersion"] = 1
        let v1 = try JSONSerialization.data(withJSONObject: versionOne)
        try v1.write(to: fixture.file)
        #expect(try SettingsSchema.decode(v1).upgraded)
        let store = fixture.open()
        #expect(store.current == expected)
        #expect(store.current.pauseShortcut == nil)
        try store.update { _ in }
        let data = try Data(contentsOf: fixture.file)
        let document = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(document["schemaVersion"] as? Int == 2)
        #expect(try SettingsSchema.decode(data).settings == expected)
    }

    @Test func upgradeImportsLegacyValuesOnceAndReusesTheFileOnLaterLaunches() throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        let shortcut = RecordingShortcut(code: "KeyK", option: true)
        let bookmark = Data([0, 1, 2])
        let legacy = fixture.legacy
        legacy.set(2, forKey: "appearancePreference")
        legacy.set("zh-Hans", forKey: "languagePreference")
        legacy.set(false, forKey: "shortcutsEnabled")
        legacy.set(try JSONEncoder().encode(shortcut), forKey: "shortcut")
        legacy.set(false, forKey: "recordingCountdown")
        legacy.set(false, forKey: "showCursor")
        legacy.set(true, forKey: "highlightClicks")
        legacy.set(60, forKey: "captureFPS")
        legacy.set(3, forKey: "recordingAudioSources")
        legacy.set("recording-mic", forKey: "microphoneID")
        legacy.set("crosshair", forKey: "areaSelectionGuides")
        legacy.set("camera", forKey: "cameraOnlyVideoDevice")
        legacy.set("camera-mic", forKey: "cameraOnlyMicrophoneDevice")
        legacy.set("usb", forKey: "usbScreenDevice")
        legacy.set(false, forKey: "loopPlayback")
        legacy.set(false, forKey: "loopExports")
        legacy.set(true, forKey: "lossyGIF")
        legacy.set("/tmp/export", forKey: "exportFolderPath")
        legacy.set(bookmark, forKey: "exportFolderBookmark")
        legacy.set(true, forKey: "allowLocalAgentAccess")
        legacy.set(true, forKey: "resumeScreenRecordingAfterPermission")

        let firstLaunch = fixture.open()
        try firstLaunch.update { _ in }
        let current = firstLaunch.current
        #expect(current == Kap2Settings(
            appearance: .dark, languagePreference: "zh-Hans", shortcutsEnabled: false, shortcut: shortcut,
            recordingCountdown: false, showCursor: false, highlightClicks: true, captureFPS: 60,
            systemAudio: true, microphone: true, microphoneID: "recording-mic", areaSelectionGuides: "crosshair",
            cameraOnlyVideoDevice: "camera", cameraOnlyMicrophoneDevice: "camera-mic", usbScreenDevice: "usb",
            loopPlayback: false, loopExports: false, lossyGIF: true, exportFolderPath: "/tmp/export",
            exportFolderBookmark: bookmark
        ))
        let fileData = try Data(contentsOf: fixture.file)
        let document = try #require(JSONSerialization.jsonObject(with: fileData) as? [String: Any])
        let entries = try #require(document["settings"] as? [String: Any])
        #expect(entries["allowLocalAgentAccess"] == nil)
        #expect(entries["resumeScreenRecordingAfterPermission"] == nil)
        #expect(legacy.integer(forKey: "captureFPS") == 60)

        legacy.set(30, forKey: "captureFPS")
        let nextLaunch = fixture.open()
        try nextLaunch.update { _ in }
        #expect(nextLaunch.current == current)
        #expect(try Data(contentsOf: fixture.file) == fileData)
    }

    @Test func concurrentUpdatesReadTheMostRecentSettingsBeforeWriting() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        let first = fixture.open()
        let second = fixture.open()

        async let fps: Void = first.update { $0.captureFPS = 60 }
        async let appearance: Void = second.update { $0.appearance = .dark }
        _ = try await (fps, appearance)

        let result = fixture.open().current
        #expect(result.captureFPS == 60)
        #expect(result.appearance == .dark)
    }

    @Test(arguments: [Data("{".utf8), Data(#"{"schemaVersion":3,"settings":{"futureOption":true}}"#.utf8)])
    func unsupportedOrDamagedSettingsArePreserved(_ data: Data) throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        try data.write(to: fixture.file)

        let store = fixture.open()
        let issue = try #require(store.issue)
        #expect(throws: issue) { try store.update { $0.captureFPS = 60 } }
        #expect(try Data(contentsOf: fixture.file) == data)
    }

    @Test func migrationsRunInOrderAndRequireTheNextVersion() throws {
        let original = Data(#"{"schemaVersion":1}"#.utf8)
        let versionTwo = Data(#"{"schemaVersion":2,"fps":60}"#.utf8)
        let versionThree = Data(#"{"schemaVersion":3,"captureFPS":60}"#.utf8)
        let migrated = try SettingsSchema.upgrade(original, to: 3, using: [
            1: { input in
                #expect(input == original)
                return versionTwo
            },
            2: { input in
                #expect(input == versionTwo)
                return versionThree
            }
        ])
        #expect(migrated == versionThree)
        #expect(throws: SettingsFileError.unsupportedVersion(2)) {
            try SettingsSchema.upgrade(original, to: 3, using: [1: { _ in versionTwo }])
        }
        #expect(throws: SettingsFileError.unreadable) {
            try SettingsSchema.upgrade(original, to: 3, using: [1: { _ in versionThree }])
        }
    }
}

private struct SettingsFixture {
    private let suite = "com.bubkoo.kap2.settings-test.\(UUID().uuidString)"
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let legacy: UserDefaults

    init() throws {
        legacy = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    var file: URL { directory.appending(path: "settings.json") }
    func open() -> SettingsStore { SettingsStore(file: file, legacyDefaults: legacy) }

    func cleanUp() {
        legacy.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
}
