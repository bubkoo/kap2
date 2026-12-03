import Foundation

enum ExternalTool {
    private static let systemPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
    private static let fullFFmpegPaths = ["/opt/homebrew/opt/ffmpeg-full/bin", "/usr/local/opt/ffmpeg-full/bin"]

    static func executable(_ name: String) -> URL? {
        executables(name).first
    }

    static func executables(_ name: String) -> [URL] {
        let bundled = Bundle.main.resourceURL?.appending(path: "tools/\(name)")
        let custom = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        let paths = custom + systemPaths + (name == "ffmpeg" ? fullFFmpegPaths : [])
        let candidates = [bundled].compactMap { $0 } + paths.map { URL(filePath: $0).appending(path: name) }
        var seen = Set<URL>()
        return candidates.filter {
            FileManager.default.isExecutableFile(atPath: $0.path) && seen.insert($0.resolvingSymlinksInPath()).inserted
        }
    }

    static func environment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let bundledTools = Bundle.main.resourceURL?.appending(path: "tools").path
        environment["PATH"] = ([bundledTools, environment["PATH"]].compactMap { $0 } + systemPaths).joined(separator: ":")
        return environment
    }

    static func run(_ executable: URL, arguments: [String], input: Data? = nil,
                    directory: URL? = nil, fallbackExecutables: [URL] = []) async throws -> Data {
        let files = FileManager.default
        let workspace = files.temporaryDirectory.appending(path: "Kap2-tool-\(UUID().uuidString)")
        try files.createDirectory(at: workspace, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: workspace) }
        let stdout = workspace.appending(path: "stdout")
        let stderr = workspace.appending(path: "stderr")
        try Data().write(to: stdout)
        try Data().write(to: stderr)
        let output = try FileHandle(forWritingTo: stdout)
        defer { try? output.close() }
        let errors = try FileHandle(forWritingTo: stderr)
        defer { try? errors.close() }
        let stdin = workspace.appending(path: "stdin")
        try (input ?? Data()).write(to: stdin)
        let suppliedInput = try FileHandle(forReadingFrom: stdin)
        defer { try? suppliedInput.close() }

        var firstLaunchError: (any Error)?
        for candidate in [executable] + fallbackExecutables {
            try Task.checkCancellation()
            let process = Process()
            process.executableURL = candidate
            process.arguments = arguments
            process.currentDirectoryURL = directory
            process.standardInput = suppliedInput
            process.standardOutput = output
            process.standardError = errors
            process.environment = environment()

            let running = ToolRun(process)
            let status: Int32
            do {
                status = try await withTaskCancellationHandler {
                    try await running.wait()
                } onCancel: {
                    running.cancel()
                }
            } catch {
                // No process started, so the next candidate can use the same input and output.
                try Task.checkCancellation()
                if firstLaunchError == nil { firstLaunchError = error }
                continue
            }
            try Task.checkCancellation()
            guard status == 0 else {
                let log = (try? Data(contentsOf: stderr).suffix(4096)) ?? Data()
                let detail = String(decoding: log, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw ToolFailure(name: candidate.lastPathComponent, detail: detail)
            }
            return try Data(contentsOf: stdout)
        }
        throw firstLaunchError ?? POSIXError(.ENOENT)
    }
}

private struct ToolFailure: LocalizedError {
    let name: String
    let detail: String
    var errorDescription: String? { detail.isEmpty ? "\(name) could not finish." : detail }
}

private final class ToolRun: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var canceled = false

    init(_ process: Process) { self.process = process }

    func wait() async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                guard !canceled else { continuation.resume(throwing: CancellationError()); return }
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do { try process.run() }
                catch { process.terminationHandler = nil; continuation.resume(throwing: error) }
            }
        }
    }

    func cancel() {
        lock.withLock {
            canceled = true
            if process.isRunning { process.terminate() }
        }
    }
}
