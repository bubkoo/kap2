import AppKit

@MainActor
final class KapPluginPreferences: NSObject {
    static let shared = KapPluginPreferences()

    typealias Open = @convention(c) (UnsafePointer<CChar>?) -> Void
    typealias Changed = @convention(c) () -> Void

    private let plugins = KapPlugins.shared
    private var open: Open?
    private var changed: Changed?
    private var editing = false

    private struct Metadata: Decodable {
        let description: String?
        let repositoryURL: String?

        private enum Keys: String, CodingKey { case description, repository }
        private struct Repository: Decodable { let url: String? }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            description = try? values.decode(String.self, forKey: .description)
            repositoryURL = (try? values.decode(String.self, forKey: .repository))
                ?? (try? values.decode(Repository.self, forKey: .repository).url)
        }
    }

    struct Request: Decodable {
        enum Action: String, Decodable {
            case snapshot, cachedCatalog, discover, configure, save, install, remove, importFolder, recordService, openLink
        }
        let action: Action
        var name: String?
        var id: String?
        var enabled: Bool?
        var json: String?
        var url: String?
    }

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(catalogChanged),
                                               name: KapPlugins.changed, object: plugins)
    }

    func connect(open: @escaping Open, changed: @escaping Changed) {
        self.open = open
        self.changed = changed
    }

    @objc private func catalogChanged() { changed?() }

    func present() { open?(nil) }

    func toggleFromMenu(_ service: KapPluginService) {
        Task {
            do { try await setRecordService(service.id, enabled: !plugins.isEnabled(service)) }
            catch { L10n.describe(error).withCString { open?($0) } }
        }
    }

    func perform(_ request: Request) async throws -> Any {
        switch request.action {
        case .snapshot:
            var result: [String: Any] = ["installed": plugins.packages.map(packageInfo)]
            result["issue"] = plugins.loadError
            return result
        case .cachedCatalog:
            guard let entries = plugins.cachedRegistryPackages else { return NSNull() }
            return entries.map(Self.registryInfo)
        case .discover:
            return try await plugins.discover().map(Self.registryInfo)
        case .configure:
            let configuration = try await plugins.configuration(package(named: request.name))
            return configuration.fieldsForPreferences()
        case .save:
            guard let json = request.json else { throw KapPluginError(L10n.text("plugins.error.jsonObject")) }
            try await mutate { try await plugins.setConfig(json, package: package(named: request.name)) }
        case .install:
            guard let name = request.name else { throw KapPluginError(L10n.text("plugins.packageName.invalid")) }
            try await mutate { try await plugins.install(npmName: name) }
        case .remove:
            try await mutate { try await plugins.uninstall(package(named: request.name)) }
        case .importFolder:
            return try await mutate {
                guard let folder = await chooseFolder() else { return false }
                try await plugins.install(folder: folder)
                return true
            }
        case .recordService:
            guard let enabled = request.enabled else { throw KapPluginError(L10n.text("plugins.recordService.pickState")) }
            try await setRecordService(request.id, enabled: enabled)
        case .openLink:
            guard let url = Self.webURL(request.url), NSWorkspace.shared.open(url) else {
                throw KapPluginError(L10n.text("plugins.error.openLink"))
            }
        }
        return NSNull()
    }

    private func package(named name: String?) throws -> KapPluginPackage {
        guard let package = plugins.packages.first(where: { $0.name == name }) else {
            throw KapPluginError(L10n.text("plugins.error.notInstalled"))
        }
        return package
    }

    private func setRecordService(_ id: String?, enabled: Bool) async throws {
        try await mutate {
            guard let service = plugins.service(id, kind: .record) else {
                throw KapPluginError(L10n.text("plugins.error.serviceNotInstalled"))
            }
            guard try await plugins.setEnabled(enabled, for: service) else {
                throw KapPluginError(L10n.text("plugins.error.enableDeclined"))
            }
        }
    }

    private func mutate<T>(_ operation: @MainActor () async throws -> T) async throws -> T {
        guard !editing else { throw KapPluginError(L10n.text("plugins.error.busy")) }
        editing = true
        defer { editing = false }
        return try await operation()
    }

    private func packageInfo(_ package: KapPluginPackage) -> [String: Any] {
        let data = try? Data(contentsOf: package.root.appending(path: "package.json"))
        let metadata = data.flatMap { try? JSONDecoder().decode(Metadata.self, from: $0) }
        var result: [String: Any] = ["name": package.name, "version": package.version, "hasConfig": package.hasConfig,
            "services": package.services.filter { $0.kind == .record }.map { service in
                ["id": service.id, "title": service.title, "enabled": plugins.isEnabled(service)] as [String: Any]
            }]
        result["description"] = metadata?.description.flatMap { $0.isEmpty ? nil : $0 }
            ?? package.services.map(\.title).joined(separator: ", ")
        result["url"] = Self.webURL(metadata?.repositoryURL)?.absoluteString
        return result
    }

    private static func registryInfo(_ entry: KapPlugins.RegistryPackage) -> [String: Any] {
        var result: [String: Any] = ["name": entry.name, "version": entry.version]
        result["description"] = entry.description
        result["url"] = webURL(entry.links?.repository)?.absoluteString
            ?? "https://www.npmjs.com/package/\(entry.name)"
        return result
    }

    private static func webURL(_ string: String?) -> URL? {
        guard let string else { return nil }
        let address = string.hasPrefix("git+") ? String(string.dropFirst(4)) : string
        guard let url = URL(string: address), url.scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    private func chooseFolder() async -> URL? {
        let panel = NSOpenPanel()
        panel.title = L10n.text("plugins.import.title")
        panel.message = L10n.text("plugins.import.trust")
        panel.prompt = L10n.text("plugins.import.action")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        return await withCheckedContinuation { continuation in
            let finish: (NSApplication.ModalResponse) -> Void = { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
            if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) }
            else { panel.begin(completionHandler: finish) }
        }
    }
}

private extension KapPluginConfiguration {
    func fieldsForPreferences() -> [String: Any] {
        ["values": values, "groups": groups.map { group in
            var result: [String: Any] = ["title": group.title, "fields": group.fields.map { field in
                var entry: [String: Any] = ["name": field.name, "title": field.title,
                                           "type": field.type, "required": field.required]
                entry["description"] = field.description
                entry["options"] = field.options
                return entry
            }]
            result["description"] = group.description
            return result
        }]
    }
}

@_cdecl("kap2_connect_plugin_preferences")
@MainActor
func kap2ConnectPluginPreferences(_ open: @escaping KapPluginPreferences.Open,
                                  _ changed: @escaping KapPluginPreferences.Changed) {
    KapPluginPreferences.shared.connect(open: open, changed: changed)
}

typealias KapPluginReply = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void

@_cdecl("kap2_plugin_preference")
@MainActor
func kap2PluginPreference(_ json: UnsafePointer<CChar>, _ context: UnsafeMutableRawPointer,
                          _ reply: @escaping KapPluginReply) {
    let input = Data(String(cString: json).utf8)
    Task { @MainActor in
        let result: [String: Any]
        do {
            let request = try JSONDecoder().decode(KapPluginPreferences.Request.self, from: input)
            result = ["value": try await KapPluginPreferences.shared.perform(request)]
        } catch {
            result = ["error": L10n.describe(error)]
        }
        let data = (try? JSONSerialization.data(withJSONObject: result))
            ?? (try? JSONEncoder().encode(["error": L10n.text("plugins.error.response")]))
            ?? Data("{}".utf8)
        String(decoding: data, as: UTF8.self).withCString { reply(context, $0) }
    }
}
