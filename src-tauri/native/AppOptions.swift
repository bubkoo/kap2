import AppKit
import AVFoundation
import Darwin
import ServiceManagement

@_cdecl("kap2_resize_preferences")
@MainActor
func kap2ResizePreferences(_ pointer: UnsafeMutableRawPointer, _ contentHeight: Double) {
    let window = Unmanaged<NSWindow>.fromOpaque(pointer).takeUnretainedValue()
    guard let screen = window.screen ?? NSScreen.main else { return }
    let available = screen.visibleFrame.insetBy(dx: 0, dy: 16)
    let current = window.frame
    let titleHeight = current.height - window.contentLayoutRect.height
    let height = min(max(contentHeight + titleHeight, window.minSize.height), available.height)
    let top = min(max(current.maxY, available.minY + height), available.maxY)
    let frame = NSRect(x: current.minX, y: top - height, width: current.width, height: height)
    guard frame != current else { return }
    let animate = window.isVisible && !window.inLiveResize && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    window.setFrame(frame, display: window.isVisible, animate: animate)
}

@MainActor
final class AppOptions: NSObject {
    static let shared = AppOptions()
    static let changed = Notification.Name("Kap2AppOptionsChanged")

    private enum Key: String {
        case showCursor, highlightClicks, captureFPS, microphoneID, loopPlayback, loopExports, lossyGIF
        case shortcutsEnabled, shortcut, exportFolderPath, exportFolderBookmark
    }

    private struct Microphone: Encodable {
        let id: String
        let title: String
    }

    private struct Snapshot: Encodable {
        let showCursor: Bool
        let highlightClicks: Bool
        let captureFPS: Int
        let microphoneID: String
        let microphones: [Microphone]
        let loopExports: Bool
        let lossyGIF: Bool
        let shortcutsEnabled: Bool
        let shortcut: RecordingShortcut
        let shortcutIssue: String?
        let exportFolder: String
        let loginStatus: String
        let issue: String?
    }

    private let defaults = UserDefaults.standard
    private var shortcutIssue: String?
    var sendSnapshot: (@convention(c) (UnsafePointer<CChar>) -> Void)?

    private override init() {
        super.init()
        defaults.register(defaults: [
            Key.showCursor.rawValue: true, Key.captureFPS.rawValue: 30,
            Key.loopPlayback.rawValue: true, Key.loopExports.rawValue: true, Key.shortcutsEnabled.rawValue: true
        ])
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refreshDevices), name: AVCaptureDevice.wasConnectedNotification, object: nil)
        center.addObserver(self, selector: #selector(refreshDevices), name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        center.addObserver(self, selector: #selector(refreshDevices), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    var showCursor: Bool { defaults.bool(forKey: Key.showCursor.rawValue) }
    var highlightClicks: Bool { showCursor && defaults.bool(forKey: Key.highlightClicks.rawValue) }
    var captureFPS: Int { defaults.integer(forKey: Key.captureFPS.rawValue) == 60 ? 60 : 30 }
    var microphoneID: String? { defaults.string(forKey: Key.microphoneID.rawValue) }
    var loopPlayback: Bool {
        get { defaults.bool(forKey: Key.loopPlayback.rawValue) }
        set { defaults.set(newValue, forKey: Key.loopPlayback.rawValue) }
    }
    var loopExports: Bool { defaults.bool(forKey: Key.loopExports.rawValue) }
    var lossyGIF: Bool { defaults.bool(forKey: Key.lossyGIF.rawValue) }
    var shortcutsEnabled: Bool { defaults.bool(forKey: Key.shortcutsEnabled.rawValue) }
    var shortcut: RecordingShortcut {
        if let data = defaults.data(forKey: Key.shortcut.rawValue),
           let shortcut = try? JSONDecoder().decode(RecordingShortcut.self, from: data), shortcut.isValid {
            return shortcut
        }
        return .standard
    }

    var exportFolder: URL {
        var stale = false
        if let bookmark = defaults.data(forKey: Key.exportFolderBookmark.rawValue),
           let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                              relativeTo: nil, bookmarkDataIsStale: &stale) {
            return url
        }
        return defaults.string(forKey: Key.exportFolderPath.rawValue).map {
            URL(filePath: $0, directoryHint: .isDirectory)
        } ?? RecordingLibrary.recordingsDirectory
    }

    func initializeShortcut() {
        do { try RecordingHotKey.shared.apply(shortcutsEnabled ? shortcut : nil) }
        catch { shortcutIssue = error.localizedDescription }
    }

    func currentMicrophoneID() -> String? {
        if let microphoneID, MediaInputs.microphones.contains(where: { $0.uniqueID == microphoneID }) {
            return microphoneID
        }
        return AVCaptureDevice.default(for: .audio)?.uniqueID
    }

    func selectMicrophone(_ id: String?, enable: Bool) {
        defaults.set(id, forKey: Key.microphoneID.rawValue)
        if enable { kap2SetAudioPreferences(kap2AudioPreferences() | 2) }
        notify()
    }

    func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Export Folder"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = exportFolder
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            self.defaults.set(url.path, forKey: Key.exportFolderPath.rawValue)
            self.defaults.set(try? url.bookmarkData(options: .minimalBookmark), forKey: Key.exportFolderBookmark.rawValue)
            self.notify()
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
        } catch { publish(issue: error.localizedDescription) }
    }

    func publish(issue: String? = nil) {
        guard let sendSnapshot else { return }
        let devices = MediaInputs.microphones.map { Microphone(id: $0.uniqueID, title: $0.localizedName) }
        let snapshot = Snapshot(showCursor: showCursor, highlightClicks: highlightClicks, captureFPS: captureFPS,
            microphoneID: microphoneID ?? "", microphones: devices, loopExports: loopExports, lossyGIF: lossyGIF,
            shortcutsEnabled: shortcutsEnabled,
            shortcut: shortcut, shortcutIssue: shortcutIssue, exportFolder: (exportFolder.path as NSString).abbreviatingWithTildeInPath,
            loginStatus: LoginPreference.status, issue: issue)
        if let data = try? JSONEncoder().encode(snapshot) {
            String(decoding: data, as: UTF8.self).withCString(sendSnapshot)
        }
    }

    func update(_ payload: Data) {
        do {
            let update = try JSONDecoder().decode(OptionUpdate.self, from: payload)
            switch update.field {
            case "showCursor":
                let enabled = try update.requireBool()
                defaults.set(enabled, forKey: Key.showCursor.rawValue)
                if !enabled { defaults.set(false, forKey: Key.highlightClicks.rawValue) }
            case "highlightClicks":
                defaults.set(try update.requireBool() && showCursor, forKey: Key.highlightClicks.rawValue)
            case "captureFPS":
                guard let fps = update.integer, fps == 30 || fps == 60 else { throw OptionError.unsupportedValue }
                defaults.set(fps, forKey: Key.captureFPS.rawValue)
            case "microphoneID":
                guard let id = update.string, id.isEmpty || MediaInputs.microphones.contains(where: { $0.uniqueID == id })
                else { throw OptionError.unavailableMicrophone }
                selectMicrophone(id.isEmpty ? nil : id, enable: false)
                return
            case "loopExports", "lossyGIF":
                defaults.set(try update.requireBool(), forKey: update.field)
            case "shortcutsEnabled":
                let enabled = try update.requireBool()
                try RecordingHotKey.shared.apply(enabled ? shortcut : nil)
                defaults.set(enabled, forKey: Key.shortcutsEnabled.rawValue)
                shortcutIssue = nil
            case "shortcut":
                guard let shortcut = update.shortcut, shortcut.isValid else { throw RecordingHotKey.ShortcutError.invalid }
                if shortcutsEnabled { try RecordingHotKey.shared.apply(shortcut) }
                defaults.set(try JSONEncoder().encode(shortcut), forKey: Key.shortcut.rawValue)
                shortcutIssue = nil
            case "openAtLogin":
                try LoginPreference.setEnabled(update.requireBool())
            default:
                throw OptionError.unsupportedValue
            }
            notify()
        } catch { publish(issue: error.localizedDescription) }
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

    private enum OptionError: LocalizedError {
        case unsupportedValue, unavailableFolder, unavailableMicrophone

        var errorDescription: String? {
            switch self {
            case .unsupportedValue: "This setting value is unsupported."
            case .unavailableFolder: "The export folder is unavailable. Choose a folder you can access."
            case .unavailableMicrophone: "This microphone is no longer connected."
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

    private enum LoginError: LocalizedError {
        case bundleRequired, conflict

        var errorDescription: String? {
            switch self {
            case .bundleRequired: "Open a packaged Kap2.app to enable startup."
            case .conflict: "An existing startup file is using Kap2’s name."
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
