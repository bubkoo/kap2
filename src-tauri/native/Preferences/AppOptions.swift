import AppKit
import AVFoundation
import Darwin
import ServiceManagement

@MainActor
final class AppOptions: NSObject {
    static let shared = AppOptions()
    static let changed = Notification.Name("Kap2AppOptionsChanged")

    private struct Microphone: Encodable {
        let id: String
        let title: String
    }

    private struct Snapshot: Encodable {
        let language: String
        let languagePreference: String
        let languageRequiresRestart: Bool
        let showCursor: Bool
        let highlightClicks: Bool
        let captureFPS: Int
        let recordingCountdown: Bool
        let microphoneID: String
        let microphones: [Microphone]
        let loopExports: Bool
        let lossyGIF: Bool
        let shortcutsEnabled: Bool
        let shortcut: RecordingShortcut
        let pauseShortcut: RecordingShortcut?
        let shortcutReference: [DesktopShortcut.ReferenceGroup]
        let shortcutIssue: String?
        let exportFolder: String
        let loginStatus: String
        let issue: String?
    }

    private let settings = SettingsStore.shared
    private var shortcutIssue: String?
    var lastSaveAsFolder: URL?
    var sendSnapshot: (@convention(c) (UnsafePointer<CChar>) -> Void)?

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refreshDevices), name: AVCaptureDevice.wasConnectedNotification, object: nil)
        center.addObserver(self, selector: #selector(refreshDevices), name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        center.addObserver(self, selector: #selector(refreshDevices), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    var showCursor: Bool { settings.current.showCursor }
    var highlightClicks: Bool {
        let current = settings.current
        return current.showCursor && current.highlightClicks
    }
    var captureFPS: Int { settings.current.captureFPS }
    var recordingCountdown: Bool { settings.current.recordingCountdown }
    var microphoneID: String? { settings.current.microphoneID }
    var loopPlayback: Bool { settings.current.loopPlayback }
    var loopExports: Bool { settings.current.loopExports }
    var lossyGIF: Bool { settings.current.lossyGIF }
    var shortcutsEnabled: Bool { settings.current.shortcutsEnabled }
    var shortcut: RecordingShortcut { settings.current.shortcut }

    var exportFolder: URL {
        let current = settings.current
        var stale = false
        if let bookmark = current.exportFolderBookmark,
           let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                              relativeTo: nil, bookmarkDataIsStale: &stale) {
            return url
        }
        return current.exportFolderPath.map {
            URL(filePath: $0, directoryHint: .isDirectory)
        } ?? RecordingLibrary.recordingsDirectory
    }

    func initialize() {
        // Materialize legacy settings or upgrade an older file when the desktop app starts.
        try? settings.update { _ in }
        do { try applyShortcuts(settings.current) }
        catch { shortcutIssue = L10n.describe(error) }
    }

    func selectMicrophone(_ id: String?, enable: Bool) {
        do {
            try settings.update {
                $0.microphoneID = id
                if enable { $0.microphone = true }
            }
            if enable { publishAudioPreferences() }
            notify()
        } catch { publish(issue: L10n.describe(error)) }
    }

    func setLoopPlayback(_ enabled: Bool) {
        do { try settings.update { $0.loopPlayback = enabled } }
        catch { publish(issue: L10n.describe(error)) }
    }

    func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.title = L10n.text("preferences.export.chooseFolder")
        panel.prompt = L10n.text("common.choosePlain")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = exportFolder
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let bookmark = try? url.bookmarkData(options: .minimalBookmark)
                try self.settings.update {
                    $0.exportFolderPath = url.path
                    $0.exportFolderBookmark = bookmark
                }
                self.lastSaveAsFolder = nil
                self.notify()
            } catch { self.publish(issue: L10n.describe(error)) }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) }
        else { panel.begin(completionHandler: finish) }
    }

    func revealExportFolder() {
        let url = exportFolder
        do {
            if url == RecordingLibrary.recordingsDirectory {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
            guard NSWorkspace.shared.open(url) else { throw OptionError.unavailableFolder }
        } catch { publish(issue: L10n.describe(error)) }
    }

    func publish(issue: String? = nil) {
        guard let sendSnapshot else { return }
        let devices = MediaInputs.microphones.map { Microphone(id: $0.uniqueID, title: $0.localizedName) }
        let saved = settings.current
        let snapshot = Snapshot(language: L10n.language, languagePreference: L10n.languagePreference,
            languageRequiresRestart: L10n.languageRequiresRestart, showCursor: showCursor,
            highlightClicks: highlightClicks, captureFPS: captureFPS,
            recordingCountdown: recordingCountdown,
            microphoneID: microphoneID ?? "", microphones: devices, loopExports: loopExports, lossyGIF: lossyGIF,
            shortcutsEnabled: shortcutsEnabled,
            shortcut: shortcut, pauseShortcut: saved.pauseShortcut, shortcutReference: DesktopShortcut.reference,
            shortcutIssue: shortcutIssue ?? (DesktopShortcut.conflicts(with: shortcut) ? L10n.text("preferences.shortcut.conflict") : nil),
            exportFolder: (exportFolder.path as NSString).abbreviatingWithTildeInPath,
            loginStatus: LoginPreference.status, issue: issue ?? settings.issue.map(L10n.describe))
        if let data = try? JSONEncoder().encode(snapshot) {
            String(decoding: data, as: UTF8.self).withCString(sendSnapshot)
        }
    }

    func update(_ payload: Data) {
        do {
            let update = try JSONDecoder().decode(OptionUpdate.self, from: payload)
            switch update.field {
            case "languagePreference":
                guard let language = update.string, try L10n.setLanguagePreference(language)
                else { throw OptionError.unsupportedValue }
            case "showCursor":
                let enabled = try update.requireBool()
                try settings.update {
                    $0.showCursor = enabled
                    if !enabled { $0.highlightClicks = false }
                }
            case "highlightClicks":
                let enabled = try update.requireBool()
                try settings.update { $0.highlightClicks = enabled && $0.showCursor }
            case "captureFPS":
                guard let fps = update.integer, fps == 30 || fps == 60 else { throw OptionError.unsupportedValue }
                try settings.update { $0.captureFPS = fps }
            case "microphoneID":
                guard let id = update.string, id.isEmpty || MediaInputs.microphones.contains(where: { $0.uniqueID == id })
                else { throw OptionError.unavailableMicrophone }
                selectMicrophone(id.isEmpty ? nil : id, enable: false)
                return
            case "recordingCountdown":
                let enabled = try update.requireBool()
                try settings.update { $0.recordingCountdown = enabled }
            case "loopExports":
                let enabled = try update.requireBool()
                try settings.update { $0.loopExports = enabled }
            case "lossyGIF":
                let enabled = try update.requireBool()
                try settings.update { $0.lossyGIF = enabled }
            case "shortcutsEnabled":
                let enabled = try update.requireBool()
                try updateShortcut { $0.shortcutsEnabled = enabled }
            case "shortcut":
                guard let shortcut = update.shortcut, shortcut.isValid else { throw RecordingHotKey.ShortcutError.invalid }
                guard !DesktopShortcut.conflicts(with: shortcut) else { throw RecordingHotKey.ShortcutError.conflict }
                try updateShortcut { $0.shortcut = shortcut }
            case "pauseShortcut":
                if update.boolean == false { try updateShortcut { $0.pauseShortcut = nil } }
                else {
                    guard let shortcut = update.shortcut, shortcut.isValid else { throw RecordingHotKey.ShortcutError.invalid }
                    guard !DesktopShortcut.conflicts(with: shortcut) else { throw RecordingHotKey.ShortcutError.conflict }
                    try updateShortcut { $0.pauseShortcut = shortcut }
                }
            case "openAtLogin":
                try LoginPreference.setEnabled(update.requireBool())
            default:
                throw OptionError.unsupportedValue
            }
            notify()
        } catch { publish(issue: L10n.describe(error)) }
    }

    private func updateShortcut(_ change: (inout Kap2Settings) -> Void) throws {
        let hotKey = RecordingHotKey.shared
        let previousRecord = hotKey.active(.record)
        let previousPause = hotKey.active(.pause)
        do {
            try settings.update {
                change(&$0)
                if $0.pauseShortcut == $0.shortcut { throw RecordingHotKey.ShortcutError.conflict }
                try applyShortcuts($0)
            }
            shortcutIssue = nil
        } catch {
            do { try hotKey.apply(record: previousRecord, pause: previousPause) }
            catch { shortcutIssue = L10n.describe(error) }
            throw error
        }
    }

    private func applyShortcuts(_ settings: Kap2Settings) throws {
        try RecordingHotKey.shared.apply(record: settings.shortcutsEnabled ? settings.shortcut : nil,
                                         pause: settings.shortcutsEnabled ? settings.pauseShortcut : nil)
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changed, object: self)
        publish()
    }

    @objc nonisolated private func refreshDevices() {
        Task { @MainActor [weak self] in self?.publish() }
    }

    private struct OptionUpdate: Decodable {
        let field: String
        var boolean: Bool?
        var integer: Int?
        var string: String?
        var shortcut: RecordingShortcut?

        func requireBool() throws -> Bool {
            guard let boolean else { throw OptionError.unsupportedValue }
            return boolean
        }
    }

    private enum OptionError: Kap2DisplayError {
        case unsupportedValue, unavailableFolder, unavailableMicrophone

        var localizationKey: String {
            switch self {
            case .unsupportedValue: "preferences.error.unsupported"
            case .unavailableFolder: "preferences.error.folder"
            case .unavailableMicrophone: "preferences.error.microphone"
            }
        }
    }
}

@MainActor
private enum LoginPreference {
    static var status: String {
        switch SMAppService.mainApp.status {
        case .enabled: "enabled"
        case .requiresApproval: "requiresApproval"
        case .notRegistered, .notFound:
            if agentIsInstalled { "enabled" }
            else { isAppBundle ? "off" : "unavailable" }
        @unknown default: "unavailable"
        }
    }

    private static let label = "com.bubkoo.kap2.login"
    private static let agent = URL.libraryDirectory.appending(path: "LaunchAgents/\(label).plist")
    private static var isAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" }
    private static var agentIsInstalled: Bool { installedLabel == label }

    private static var installedLabel: String? {
        guard let data = try? Data(contentsOf: agent),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        else { return nil }
        return plist["Label"] as? String
    }

    static func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        let files = FileManager.default
        if !enabled {
            if service.status == .enabled || service.status == .requiresApproval { try service.unregister() }
            if agentIsInstalled { try files.removeItem(at: agent) }
            return
        }
        if service.status == .enabled || service.status == .requiresApproval || agentIsInstalled { return }
        guard isAppBundle else { throw LoginError.bundleRequired }
        if service.status == .notRegistered {
            try service.register()
            return
        }
        // Ad-hoc builds outside the application directories may have no SMAppService entry.
        // A user LaunchAgent opens this exact bundle once at the next login.
        guard !files.fileExists(atPath: agent.path) else { throw LoginError.conflict }
        let propertyList: [String: Any] = [
            "Label": label, "RunAtLoad": true,
            "ProgramArguments": ["/usr/bin/open", "-g", Bundle.main.bundleURL.path]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: propertyList, format: .xml, options: 0)
        try files.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staged = agent.deletingLastPathComponent().appending(path: ".Kap2-login-\(UUID().uuidString)")
        defer { try? files.removeItem(at: staged) }
        try data.write(to: staged, options: .withoutOverwriting)
        guard renamex_np(staged.path, agent.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private enum LoginError: Kap2DisplayError {
        case bundleRequired, conflict

        var localizationKey: String {
            switch self {
            case .bundleRequired: "preferences.error.loginBundle"
            case .conflict: "preferences.error.loginConflict"
            }
        }
    }
}

@_cdecl("kap2_set_app_options_callback")
@MainActor
func kap2SetAppOptionsCallback(_ callback: @escaping @convention(c) (UnsafePointer<CChar>) -> Void) {
    AppOptions.shared.sendSnapshot = callback
}

@_cdecl("kap2_publish_app_options")
@MainActor
func kap2PublishAppOptions() { AppOptions.shared.publish() }

@_cdecl("kap2_update_app_option")
@MainActor
func kap2UpdateAppOption(_ value: UnsafePointer<CChar>?) {
    if let value { AppOptions.shared.update(Data(String(cString: value).utf8)) }
}

@_cdecl("kap2_choose_export_folder")
@MainActor
func kap2ChooseExportFolder() { AppOptions.shared.chooseExportFolder() }

@_cdecl("kap2_reveal_export_folder")
@MainActor
func kap2RevealExportFolder() { AppOptions.shared.revealExportFolder() }

@_cdecl("kap2_open_login_items_settings")
@MainActor
func kap2OpenLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
