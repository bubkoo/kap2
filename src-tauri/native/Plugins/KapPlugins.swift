import AppKit
import AVFoundation
import CryptoKit
import Darwin

struct KapPluginError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum KapPluginKind: String, Codable {
    case edit, share, record
}

struct KapPluginService: Identifiable {
    fileprivate struct Descriptor: Codable {
        let kind: KapPluginKind
        let index: Int
        let title: String
        let formats: [VideoExport]
    }

    let id: String
    fileprivate let packageID: UUID
    fileprivate let descriptor: Descriptor
    var kind: KapPluginKind { descriptor.kind }
    var title: String { descriptor.title }
    var formats: [VideoExport] { descriptor.formats }
}

struct KapPluginConfiguration {
    struct Field {
        let name: String
        let title: String
        let type: String
        let description: String?
        let required: Bool
        let options: [Any]?

        init?(_ field: [String: Any]) {
            guard let name = field["name"] as? String else { return nil }
            self.name = name
            title = field["title"] as? String ?? name
            type = field["type"] as? String ?? "string"
            description = field["description"] as? String
            required = field["required"] as? Bool ?? false
            options = field["options"] as? [Any]
        }
    }

    struct Group {
        let title: String
        let description: String?
        let fields: [Field]

        init?(_ group: [String: Any]) {
            guard let title = group["title"] as? String,
                  let items = group["fields"] as? [[String: Any]], !items.isEmpty else { return nil }
            self.title = title
            description = group["description"] as? String
            fields = items.compactMap(Field.init)
        }
    }

    let groups: [Group]
    let values: [String: Any]
}

struct KapPluginPackage: Codable, Identifiable {
    let id: UUID
    let name: String
    let version: String
    let root: URL
    let hasConfig: Bool
    fileprivate let descriptors: [KapPluginService.Descriptor]

    var services: [KapPluginService] {
        descriptors.map { descriptor in
            KapPluginService(id: "\(id.uuidString):\(descriptor.kind.rawValue):\(descriptor.index)",
                             packageID: id, descriptor: descriptor)
        }
    }
}

@MainActor
final class KapPlugins {
    static let shared = KapPlugins()
    static let changed = Notification.Name("Kap2PluginsChanged")

    private struct Catalog: Codable {
        var packages: [KapPluginPackage] = []
        var enabled: Set<String> = []
    }

    private struct Manifest: Decodable {
        let name: String
        let version: String
        let services: [KapPluginService.Descriptor]
        let hasConfig: Bool
    }

    struct RegistryPackage: Codable, Sendable {
        struct Links: Codable, Sendable { let repository: String? }
        let name: String
        let version: String
        let description: String?
        let links: Links?
    }

    private struct RegistrySearch: Decodable {
        struct Result: Decodable { let package: RegistryPackage }
        let objects: [Result]
    }

    private let directory: URL
    private let registryCacheFile: URL
    private let host: KapPluginHost
    private var catalog = Catalog()
    private var registryRefresh: Task<[RegistryPackage], Error>?
    private(set) lazy var cachedRegistryPackages: [RegistryPackage]? =
        try? JSONDecoder().decode([RegistryPackage].self, from: Data(contentsOf: registryCacheFile))
    private(set) var loadError: String?

    var packages: [KapPluginPackage] { catalog.packages }
    var enabledServices: [KapPluginService] { services(.record).filter { catalog.enabled.contains($0.id) } }

    func discover() async throws -> [RegistryPackage] {
        if let registryRefresh { return try await registryRefresh.value }

        let task = Task { try await fetchRegistry() }
        registryRefresh = task
        defer { registryRefresh = nil }
        return try await task.value
    }

    private func fetchRegistry() async throws -> [RegistryPackage] {
        let url = URL(string: "https://registry.npmjs.org/-/v1/search?text=keywords%3Akap-plugin&size=100")!
        let request = URLRequest(url: url, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw KapPluginError(L10n.text("plugins.error.catalog"))
        }
        let results = try JSONDecoder().decode(RegistrySearch.self, from: data)
        let packages = results.objects.map(\.package).filter { Self.isRegistryName($0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        cachedRegistryPackages = packages
        if let cache = try? JSONEncoder().encode(packages) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                      attributes: [.posixPermissions: 0o700])
            try? cache.write(to: registryCacheFile, options: .atomic)
        }
        return packages
    }

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Kap2/Plugins", directoryHint: .isDirectory),
         script: URL? = nil) {
        self.directory = directory
        registryCacheFile = directory.appending(path: "registry-cache.json")
        host = KapPluginHost(directory: directory, script: script)
        let url = directory.appending(path: "plugins.json")
        if FileManager.default.fileExists(atPath: url.path) {
            do { catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url)) }
            catch { loadError = L10n.text("plugins.error.readInstalled", ["detail": L10n.describe(error)]) }
        }
    }

    func services(_ kind: KapPluginKind) -> [KapPluginService] {
        packages.flatMap(\.services).filter { $0.descriptor.kind == kind }
    }

    func service(_ id: String?, kind: KapPluginKind) -> KapPluginService? {
        guard let id else { return nil }
        return services(kind).first { $0.id == id }
    }

    func isEnabled(_ service: KapPluginService) -> Bool { catalog.enabled.contains(service.id) }

    func install(folder: URL) async throws {
        try await install { workspace in
            let package = workspace.appending(path: "package", directoryHint: .isDirectory)
            try FileManager.default.copyItem(at: folder, to: package)
            return package
        }
    }

    func install(npmName name: String) async throws {
        guard Self.isRegistryName(name) else {
            throw KapPluginError(L10n.text("plugins.packageName.invalid"))
        }
        guard let npm = ExternalTool.executable("npm") else {
            throw KapPluginError(L10n.text("plugins.error.npmRequired"))
        }
        try await install { workspace in
            _ = try await ExternalTool.run(npm, arguments: [
                "install", "--prefix", workspace.path, "--ignore-scripts", "--no-audit", "--no-fund", "--", name
            ], directory: workspace)
            return workspace.appending(path: "node_modules/\(name)", directoryHint: .isDirectory)
        }
    }

    private static func isRegistryName(_ name: String) -> Bool {
        name.range(of: #"^kap-[a-z0-9][a-z0-9._-]*$"#, options: .regularExpression) != nil
    }

    private func install(_ prepare: (URL) async throws -> URL) async throws {
        if let loadError { throw KapPluginError(loadError) }
        let id = UUID()
        let workspace = directory.appending(path: id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var installed = false
        defer { if !installed { try? FileManager.default.removeItem(at: workspace) } }
        let root = try await prepare(workspace)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "package.json"))) as? [String: Any]
        if let name = manifest?["name"] as? String, packages.contains(where: { $0.name == name }) {
            throw KapPluginError(L10n.text("plugins.error.alreadyInstalled", ["name": name]))
        }
        let result = try await host.call("install", fields: fields(root: root, id: id))
        let metadata = try JSONDecoder().decode(Manifest.self, from: JSONSerialization.data(withJSONObject: result))
        var next = catalog
        next.packages.append(KapPluginPackage(id: id, name: metadata.name, version: metadata.version,
            root: root, hasConfig: metadata.hasConfig, descriptors: metadata.services))
        try save(next)
        installed = true
    }

    func uninstall(_ package: KapPluginPackage) async throws {
        try await host.call("uninstall", fields: fields(root: package.root, id: package.id))
        var next = catalog
        next.packages.removeAll { $0.id == package.id }
        next.enabled.subtract(package.services.map(\.id))
        try save(next)
        try FileManager.default.removeItem(at: directory.appending(path: package.id.uuidString))
    }

    func configuration(_ package: KapPluginPackage) async throws -> KapPluginConfiguration {
        let result = try await host.call("getConfig", fields: fields(root: package.root, id: package.id))
        let groups = (result["groups"] as? [[String: Any]] ?? []).compactMap(KapPluginConfiguration.Group.init)
        return KapPluginConfiguration(groups: groups, values: result["value"] as? [String: Any] ?? [:])
    }

    func setConfig(_ json: String, package: KapPluginPackage) async throws {
        let value = try JSONSerialization.jsonObject(with: Data(json.utf8))
        var payload = fields(root: package.root, id: package.id)
        payload["value"] = value
        try await host.call("setConfig", fields: payload)
    }

    func setEnabled(_ enabled: Bool, for service: KapPluginService) async throws -> Bool {
        var next = catalog
        if enabled {
            var payload = try fields(for: service)
            payload["hook"] = "willEnable"
            let response = try await host.call("record", fields: payload)
            guard response["enabled"] as? Bool == true else { return false }
            next = catalog
            next.enabled.insert(service.id)
        } else {
            next.enabled.remove(service.id)
        }
        try save(next)
        return true
    }

    func edit(_ service: KapPluginService, input: URL, output: URL, format: VideoExport, size: ExportSize,
              fps: Int, duration: Double, muteAudio: Bool, loops: Bool,
              progress: @escaping KapPluginHost.Progress) async throws {
        var payload = try fields(for: service)
        let inputHasAudio = try await Self.hasAudio(in: input)
        payload["inputPath"] = input.path
        payload["outputPath"] = output.path
        payload["ffmpeg"] = ExternalTool.executable("ffmpeg")?.path
        payload["exportOptions"] = ["width": size.width, "height": size.height, "format": format.rawValue,
                                     "fps": fps, "duration": duration, "isMuted": muteAudio || !inputHasAudio,
                                     "loop": loops]
        try await host.call("edit", fields: payload, timeout: .seconds(1800), progress: progress)
        let outputValues = try? output.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard outputValues?.isRegularFile == true, outputValues?.isSymbolicLink != true,
              (outputValues?.fileSize ?? 0) > 0 else {
            throw KapPluginError(L10n.text("plugins.error.noMP4", ["name": service.title]))
        }
    }

    private nonisolated static func hasAudio(in input: URL) async throws -> Bool {
        let tracks = try await AVURLAsset(url: input).loadTracks(withMediaType: .audio)
        return !tracks.isEmpty
    }

    func share(_ service: KapPluginService, file: URL, format: VideoExport,
               progress: @escaping KapPluginHost.Progress, fileFor: @escaping KapPluginHost.FileProvider) async throws {
        var payload = try fields(for: service)
        payload["format"] = format.rawValue
        payload["prettyFormat"] = format.title
        payload["defaultFileName"] = file.lastPathComponent
        payload["file"] = file.path
        try await host.call("share", fields: payload, timeout: .seconds(1800), progress: progress, fileFor: fileFor)
    }

    func record(_ service: KapPluginService, hook: String, session: UUID, options: [String: Any],
                persistedState: [String: Any]? = nil) async throws -> [String: Any] {
        var payload = try fields(for: service)
        payload["hook"] = hook
        payload["session"] = session.uuidString
        payload["apertureOptions"] = options
        payload["persistedState"] = persistedState
        return try await host.call("record", fields: payload, timeout: .seconds(8))
    }

    func forgetRecording(_ id: UUID) async {
        _ = try? await host.call("forgetRecording", fields: ["session": id.uuidString], timeout: .seconds(2))
    }

    func acceptLink(_ url: URL) -> Bool {
        guard url.scheme == "kap2", url.host == "plugins" else { return false }
        let parts = url.path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
        guard let name = parts.first, packages.contains(where: { $0.name == name }) else { return true }
        var value = parts.count > 1 ? String(parts[1]) : ""
        if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery {
            value += "?" + query
        }
        host.sendLink(name: String(name), value: value)
        return true
    }

    private func fields(root: URL, id: UUID) -> [String: Any] {
        ["root": root.path, "config": directory.appending(path: "\(id.uuidString)/config.json").path]
    }

    private func fields(for service: KapPluginService) throws -> [String: Any] {
        guard let package = packages.first(where: { $0.id == service.packageID }) else {
            throw KapPluginError(L10n.text("plugins.error.notInstalled"))
        }
        var payload = fields(root: package.root, id: package.id)
        payload["kind"] = service.descriptor.kind.rawValue
        payload["index"] = service.descriptor.index
        payload["title"] = service.title
        return payload
    }

    private func save(_ next: Catalog) throws {
        if let loadError { throw KapPluginError(loadError) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(next).write(to: directory.appending(path: "plugins.json"), options: .atomic)
        catalog = next
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

@_cdecl("kap2_accept_plugin_link")
@MainActor
func kap2AcceptPluginLink(_ value: UnsafePointer<CChar>?) {
    if let value, let url = URL(string: String(cString: value)) { _ = KapPlugins.shared.acceptLink(url) }
}

@MainActor
final class KapPluginHost {
    typealias Progress = (String, Double?) -> Void
    typealias FileProvider = (VideoExport) async throws -> URL

    private struct Request {
        let continuation: CheckedContinuation<Data, Error>
        let progress: Progress?
        let fileFor: FileProvider?
        let timer: Task<Void, Never>
    }

    private let directory: URL
    private let script: URL?
    private var process: Process?
    private var generation: UUID?
    private var input: FileHandle?
    private var output: FileHandle?
    private var buffer = Data()
    private var requests: [UUID: Request] = [:]

    init(directory: URL, script: URL?) {
        self.directory = directory
        self.script = script
    }

    @discardableResult
    func call(_ operation: String, fields: [String: Any], timeout: Duration = .seconds(60),
              progress: Progress? = nil, fileFor: FileProvider? = nil) async throws -> [String: Any] {
        try Task.checkCancellation()
        try start()
        let id = UUID()
        var message = fields
        message["id"] = id.uuidString
        message["op"] = operation
        let reply: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timer = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.cancel(id, with: KapPluginError(L10n.text("plugins.error.timeout")))
                }
                requests[id] = Request(continuation: continuation, progress: progress, fileFor: fileFor, timer: timer)
                do { try send(message) }
                catch { finish(id, with: .failure(error)) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id, with: CancellationError()) }
        }
        let json = try JSONSerialization.jsonObject(with: reply) as? [String: Any]
        return json?["result"] as? [String: Any] ?? [:]
    }

    func sendLink(name: String, value: String) {
        if process?.isRunning == true { try? send(["op": "link", "name": name, "value": value]) }
    }

    private func start() throws {
        guard process?.isRunning != true else { return }
        if generation != nil { disconnect() }
        guard let script = script ?? Bundle.main.url(forResource: "kap-plugin-host", withExtension: "cjs")
                ?? Bundle.main.resourceURL?.appending(path: "resources/kap-plugin-host.cjs"),
              FileManager.default.isReadableFile(atPath: script.path) else {
            throw KapPluginError(L10n.text("plugins.error.hostMissing"))
        }
        guard let node = ExternalTool.executable("node") else {
            throw KapPluginError(L10n.text("plugins.error.nodeRequired"))
        }

        let entry = try stageHost(script)
        let stdin = Pipe()
        let stdout = Pipe()
        let process = Process()
        process.executableURL = node
        process.arguments = [entry.path, directory.deletingLastPathComponent().path,
                             Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"]
        process.currentDirectoryURL = directory.deletingLastPathComponent()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        var environment = ExternalTool.environment()
        if let messages = try? JSONEncoder().encode(L10n.pluginHostMessages) {
            environment["KAP2_PLUGIN_MESSAGES"] = String(decoding: messages, as: UTF8.self)
        }
        process.environment = environment
        let generation = UUID()
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                if bytes.isEmpty { self.disconnect() }
                else { self.receive(bytes) }
            }
        }
        // Avoid a broken pipe signal if a package exits while a request is being sent.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        self.generation = generation
        do { try process.run() }
        catch {
            self.generation = nil
            stdout.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        self.process = process
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
    }

    private func stageHost(_ resource: URL) throws -> URL {
        // Node may look for package.json above its main script. Run the bundled
        // script from Kap2's managed directory, including builds under Documents.
        let bytes = try Data(contentsOf: resource)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let runtime = directory.appending(path: ".runtime", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let entry = runtime.appending(path: "kap-plugin-host-\(digest).cjs")
        if (try? Data(contentsOf: entry)) != bytes { try bytes.write(to: entry, options: .atomic) }
        return entry
    }

    private func receive(_ bytes: Data) {
        buffer.append(bytes)
        while let newline = buffer.firstIndex(of: 10) {
            let line = Data(buffer.prefix(upTo: newline))
            buffer.removeSubrange(...newline)
            guard let response = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let key = response["id"] as? String, let id = UUID(uuidString: key),
                  let request = requests[id] else { continue }
            if let progress = response["progress"] as? [String: Any], let text = progress["text"] as? String {
                request.progress?(text, progress["fraction"] as? Double)
            } else if let token = response["fileQuery"] as? String,
                      let raw = response["fileType"] as? String, let format = VideoExport(rawValue: raw),
                      let provide = request.fileFor {
                Task {
                    var reply = ["op": "fileReply", "id": key, "token": token]
                    do { reply["path"] = try await provide(format).path }
                    catch { reply["error"] = L10n.describe(error) }
                    if requests[id] != nil { try? send(reply) }
                }
            } else if response["ok"] as? Bool == true {
                finish(id, with: .success(line))
            } else {
                finish(id, with: .failure(KapPluginError(response["error"] as? String ?? L10n.text("plugins.error.actionFailed"))))
            }
        }
    }

    private func send(_ message: [String: Any]) throws {
        guard let input else { throw KapPluginError(L10n.text("plugins.error.hostClosed")) }
        var line = try JSONSerialization.data(withJSONObject: message)
        line.append(10)
        try input.write(contentsOf: line)
    }

    private func cancel(_ id: UUID, with error: Error) {
        guard requests[id] != nil else { return }
        try? send(["op": "cancel", "id": id.uuidString])
        finish(id, with: .failure(error))
    }

    private func finish(_ id: UUID, with result: Result<Data, Error>) {
        guard let request = requests.removeValue(forKey: id) else { return }
        request.timer.cancel()
        request.continuation.resume(with: result)
    }

    private func disconnect() {
        generation = nil
        output?.readabilityHandler = nil
        try? output?.close()
        try? input?.close()
        output = nil
        input = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        buffer.removeAll()
        for id in Array(requests.keys) {
            finish(id, with: .failure(KapPluginError(L10n.text("plugins.error.hostExited"))))
        }
    }
}
