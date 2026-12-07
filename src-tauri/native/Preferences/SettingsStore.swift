import Darwin
import Foundation
import Synchronization

enum Kap2Appearance: String, Codable, Sendable {
    case system, light, dark

    init(bridgeValue: Int32) {
        self = switch bridgeValue {
        case 1: .light
        case 2: .dark
        default: .system
        }
    }

    var bridgeValue: Int32 {
        switch self {
        case .system: 0
        case .light: 1
        case .dark: 2
        }
    }
}

struct Kap2Settings: Codable, Equatable, Sendable {
    var appearance: Kap2Appearance = .system
    var languagePreference = "system"
    var shortcutsEnabled = true
    var shortcut = RecordingShortcut.standard
    var pauseShortcut: RecordingShortcut?
    var recordingCountdown = true
    var showCursor = true
    var highlightClicks = false
    var captureFPS = 30
    var systemAudio = false
    var microphone = false
    var microphoneID: String?
    var areaSelectionGuides = "grid"
    var cameraOnlyVideoDevice: String?
    var cameraOnlyMicrophoneDevice: String?
    var usbScreenDevice: String?
    var loopPlayback = true
    var loopExports = true
    var lossyGIF = false
    var exportFolderPath: String?
    var exportFolderBookmark: Data?

    var audioSources: Int32 {
        get { (systemAudio ? 1 : 0) | (microphone ? 2 : 0) }
        set {
            systemAudio = newValue & 1 != 0
            microphone = newValue & 2 != 0
        }
    }

    fileprivate var isValid: Bool {
        !languagePreference.isEmpty && shortcut.isValid && (pauseShortcut?.isValid ?? true)
            && pauseShortcut != shortcut && (captureFPS == 30 || captureFPS == 60)
            && ["grid", "crosshair", "none"].contains(areaSelectionGuides)
    }

    fileprivate static func fromLegacy(_ defaults: UserDefaults) -> Self {
        func bool(_ key: String, default fallback: Bool = false) -> Bool {
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }

        var settings = Self()
        settings.appearance = Kap2Appearance(bridgeValue: Int32(clamping: defaults.integer(forKey: "appearancePreference")))
        if let language = defaults.string(forKey: "languagePreference"), !language.isEmpty {
            settings.languagePreference = language
        }
        settings.shortcutsEnabled = bool("shortcutsEnabled", default: true)
        if let data = defaults.data(forKey: "shortcut"),
           let shortcut = try? JSONDecoder().decode(RecordingShortcut.self, from: data), shortcut.isValid {
            settings.shortcut = shortcut
        }
        settings.recordingCountdown = bool("recordingCountdown", default: true)
        settings.showCursor = bool("showCursor", default: true)
        settings.highlightClicks = bool("highlightClicks")
        settings.captureFPS = defaults.integer(forKey: "captureFPS") == 60 ? 60 : 30
        settings.audioSources = Int32(clamping: defaults.integer(forKey: "recordingAudioSources"))
        settings.microphoneID = defaults.string(forKey: "microphoneID")
        if let guides = defaults.string(forKey: "areaSelectionGuides"), ["grid", "crosshair", "none"].contains(guides) {
            settings.areaSelectionGuides = guides
        }
        settings.cameraOnlyVideoDevice = defaults.string(forKey: "cameraOnlyVideoDevice")
        settings.cameraOnlyMicrophoneDevice = defaults.string(forKey: "cameraOnlyMicrophoneDevice")
        settings.usbScreenDevice = defaults.string(forKey: "usbScreenDevice")
        settings.loopPlayback = bool("loopPlayback", default: true)
        settings.loopExports = bool("loopExports", default: true)
        settings.lossyGIF = bool("lossyGIF")
        settings.exportFolderPath = defaults.string(forKey: "exportFolderPath")
        settings.exportFolderBookmark = defaults.data(forKey: "exportFolderBookmark")
        return settings
    }
}

enum SettingsFileError: Kap2DisplayError, Equatable, Sendable {
    case unreadable
    case unsupportedVersion(Int)
    case unwritable

    var localizationKey: String {
        switch self {
        case .unreadable: "preferences.error.settingsRead"
        case .unsupportedVersion: "preferences.error.settingsVersion"
        case .unwritable: "preferences.error.settingsWrite"
        }
    }
}

enum SettingsSchema {
    static let currentVersion = 2
    typealias Migration = @Sendable (Data) throws -> Data

    // Each entry reads its keyed schema version and emits the next version.
    private static let migrations: [Int: Migration] = [
        1: { input in
            guard var document = try JSONSerialization.jsonObject(with: input) as? [String: Any],
                  document["settings"] is [String: Any] else { throw SettingsFileError.unreadable }
            // Existing profiles leave the optional pause shortcut unassigned.
            document["schemaVersion"] = 2
            return try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
        }
    ]

    private struct Header: Decodable {
        let schemaVersion: Int
    }

    private struct Document: Codable {
        let schemaVersion: Int
        let settings: Kap2Settings
    }

    static func encode(_ settings: Kap2Settings) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(Document(schemaVersion: currentVersion, settings: settings))
        data.append(0x0a)
        return data
    }

    static func decode(_ data: Data) throws -> (settings: Kap2Settings, upgraded: Bool) {
        let upgraded = try upgrade(data, to: currentVersion, using: migrations)
        let settings = try JSONDecoder().decode(Document.self, from: upgraded).settings
        guard settings.isValid else { throw SettingsFileError.unreadable }
        return (settings, data != upgraded)
    }

    static func upgrade(_ data: Data, to latest: Int, using migrations: [Int: Migration]) throws -> Data {
        let decoder = JSONDecoder()
        let version = try decoder.decode(Header.self, from: data).schemaVersion
        guard version >= 1, version <= latest else { throw SettingsFileError.unsupportedVersion(version) }
        var document = data
        for step in version..<latest {
            guard let migrate = migrations[step] else { throw SettingsFileError.unsupportedVersion(step) }
            document = try migrate(document)
            guard try decoder.decode(Header.self, from: document).schemaVersion == step + 1 else {
                throw SettingsFileError.unreadable
            }
        }
        return document
    }
}

final class SettingsStore: Sendable {
    static let shared = SettingsStore(file: URL.applicationSupportDirectory.appending(path: "Kap2/settings.json"))

    private struct State {
        var current: Kap2Settings
        var issue: SettingsFileError? = nil
    }

    private let file: URL
    private let legacy: Kap2Settings
    private let state: Mutex<State>

    init(file: URL, legacyDefaults: UserDefaults = .standard) {
        self.file = file
        let legacy = Kap2Settings.fromLegacy(legacyDefaults)
        self.legacy = legacy
        do {
            state = Mutex(State(current: try Self.load(file: file, legacy: legacy).settings))
        } catch {
            state = Mutex(State(current: legacy, issue: error as? SettingsFileError ?? .unreadable))
        }
    }

    var current: Kap2Settings { state.withLock { $0.current } }
    var issue: SettingsFileError? { state.withLock { $0.issue } }

    func update(_ change: (inout Kap2Settings) throws -> Void) throws {
        try state.withLock { state in
            do {
                try withFileLock {
                    let loaded = try Self.load(file: file, legacy: legacy)
                    var next = loaded.settings
                    try change(&next)
                    guard next.isValid else { throw SettingsFileError.unreadable }
                    if loaded.needsWrite || next != loaded.settings {
                        try persist(next)
                    }
                    state = State(current: next)
                }
            } catch let issue as SettingsFileError {
                state.issue = issue
                throw issue
            }
        }
    }

    private static func load(file: URL, legacy: Kap2Settings) throws -> (settings: Kap2Settings, needsWrite: Bool) {
        do {
            let data = try Data(contentsOf: file)
            let decoded = try SettingsSchema.decode(data)
            return (decoded.settings, decoded.upgraded)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return (legacy, true)
        } catch let error as SettingsFileError {
            throw error
        } catch {
            throw SettingsFileError.unreadable
        }
    }

    private func withFileLock(_ body: () throws -> Void) throws {
        let directory = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw SettingsFileError.unwritable
        }
        let lock = directory.appending(path: ".settings.lock")
        let descriptor = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw SettingsFileError.unwritable }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw SettingsFileError.unwritable }
        }
        try body()
    }

    private func persist(_ settings: Kap2Settings) throws {
        let staged = file.deletingLastPathComponent().appending(path: ".settings-\(UUID().uuidString)")
        let descriptor = open(staged.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw SettingsFileError.unwritable }
        defer { try? FileManager.default.removeItem(at: staged) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: SettingsSchema.encode(settings))
            try handle.synchronize()
            try handle.close()
            guard rename(staged.path, file.path) == 0 else { throw SettingsFileError.unwritable }
        } catch {
            throw SettingsFileError.unwritable
        }
    }
}
