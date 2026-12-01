import Darwin
import Dispatch
import Foundation

struct ControlClient {
    func request(_ request: ControlRequest) async throws -> ControlResponse {
        let fd = try await connect()
        defer { close(fd) }
        do {
            try ControlSocket.send(request, to: fd)
            let response = try ControlSocket.receive(ControlResponse.self, from: fd)
            if let error = response.error { throw error }
            return response
        } catch let failure as ControlFailure {
            throw failure
        } catch {
            throw ControlFailure("CONNECTION_FAILED", "Could not exchange a request with Kap2. \(error.localizedDescription)")
        }
    }

    private func connect() async throws -> Int32 {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        var launched = false
        repeat {
            do { return try ControlSocket.connect() }
            catch let error as POSIXError where error.code == .ENOENT || error.code == .ECONNREFUSED {
                if !launched { try launchKap2(); launched = true }
                try await Task.sleep(for: .milliseconds(125))
            }
        } while clock.now < deadline
        throw ControlFailure("APP_UNAVAILABLE", "Could not connect to Kap2. Open Kap2 and try again.")
    }

    private func launchKap2() throws {
        let bundle = Bundle.main.bundleURL
        let launcher = Process()
        launcher.executableURL = URL(filePath: "/usr/bin/open")
        launcher.arguments = bundle.pathExtension == "app"
            ? ["-g", bundle.path]
            : ["-g", "-b", "com.bubkoo.kap2"]
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()
    }
}

@_cdecl("kap2_run_command_line")
public func kap2RunCommandLine() {
    let arguments = Array(CommandLine.arguments.dropFirst())
    Task { await Kap2CLI.main(arguments) }
    dispatchMain()
}

private enum Kap2CLI {
    private static let usage = """
        kap2
        kap2 --mcp
        kap2 targets [--json]
        kap2 record --target TARGET_ID --duration 15s [--request-id UUID] [--wait | --no-wait] [--json]
        kap2 recording RECORDING_ID [--json]
        kap2 stop RECORDING_ID [--json]
        kap2 export --asset ASSET_ID --format mp4|gif [--start-ms MS] [--end-ms MS] [--request-id UUID] [--no-wait] [--json]
        kap2 export-status JOB_ID [--json]
        kap2 cancel-export JOB_ID [--json]

        Run without arguments to open the desktop app.
        Turn on Allow Local Agent Access in the Kap2 menu.
        Record waits for a saved MP4 by default. Durations are whole seconds from 1 to 60.
        """

    static func main(_ arguments: [String]) async {
        let diagnostics = arguments.first == "--mcp" ? FileHandle.standardError : FileHandle.standardOutput
        do {
            let success = try await run(arguments)
            exit(success ? EXIT_SUCCESS : EXIT_FAILURE)
        } catch let failure as ControlFailure {
            try? write(ControlResponse(error: failure), to: diagnostics)
            exit(EXIT_FAILURE)
        } catch {
            try? write(ControlResponse(error: ControlFailure("OPERATION_FAILED", error.localizedDescription)), to: diagnostics)
            exit(EXIT_FAILURE)
        }
    }

    private static func run(_ arguments: [String]) async throws -> Bool {
        guard let command = arguments.first, command != "--help", command != "-h" else {
            print(usage)
            return true
        }
        var options = Options(arguments: Array(arguments.dropFirst()))
        _ = options.takeFlag("--json")
        let client = ControlClient()
        switch command {
        case "targets":
            try options.finish()
            let response = try await client.request(ControlRequest(command: .targets))
            guard let targets = response.targets else { throw invalidResponse }
            try write(targets)
            return true
        case "record":
            let target = try parseID(options.take("--target"))
            let duration = try parseDuration(options.take("--duration"))
            let requestID = try options.take("--request-id").map { try parseID($0) } ?? UUID()
            let noWait = options.takeFlag("--no-wait")
            if options.takeFlag("--wait"), noWait {
                throw ControlFailure("INVALID_ARGUMENTS", "Choose either --wait or --no-wait.")
            }
            try options.finish()
            let response = try await client.request(ControlRequest(command: .record, id: requestID,
                                                                    targetID: target, durationSeconds: duration))
            guard let recording = response.recording else { throw invalidResponse }
            let result = noWait ? recording : try await wait(for: recording, client: client)
            try write(result)
            return !["failed", "interrupted"].contains(result.state)
        case "recording", "stop":
            let id = try parseID(options.arguments.first)
            options.arguments.removeFirst()
            try options.finish()
            let response = try await client.request(ControlRequest(command: command == "stop" ? .stop : .recording, id: id))
            guard let recording = response.recording else { throw invalidResponse }
            try write(recording)
            return true
        case "export":
            let asset = try parseID(options.take("--asset"))
            guard let rawFormat = try options.take("--format"), let format = ControlExportOptions.Format(rawValue: rawFormat)
            else { throw ControlFailure("INVALID_ARGUMENTS", "Select --format mp4 or --format gif.") }
            let start = try options.take("--start-ms").map(parseMilliseconds) ?? 0
            let end = try options.take("--end-ms").map(parseMilliseconds)
            let id = try options.take("--request-id").map { try parseID($0) } ?? UUID()
            let noWait = options.takeFlag("--no-wait")
            if options.takeFlag("--wait"), noWait {
                throw ControlFailure("INVALID_ARGUMENTS", "Choose either --wait or --no-wait.")
            }
            try options.finish()
            let request = ControlExportOptions(assetID: asset, format: format, startMS: start, endMS: end)
            let response = try await client.request(ControlRequest(command: .export, id: id, exportOptions: request))
            guard let job = response.export else { throw invalidResponse }
            let result = noWait ? job : try await wait(for: job, client: client)
            try write(result)
            return result.state == "completed" || (noWait && result.state == "exporting")
        case "export-status", "cancel-export":
            let id = try parseID(options.arguments.first)
            options.arguments.removeFirst()
            try options.finish()
            let response = try await client.request(ControlRequest(command: command == "cancel-export" ? .cancelExport : .exportStatus,
                                                                    id: id))
            guard let job = response.export else { throw invalidResponse }
            try write(job)
            return true
        case "--mcp":
            try options.finish()
            try await Kap2MCP.serve(client)
            return true
        default:
            throw ControlFailure("INVALID_ARGUMENTS", "Unknown command. Run kap2 --help.")
        }
    }

    private static func wait(for initial: ControlRecording, client: ControlClient) async throws -> ControlRecording {
        var state = initial
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(initial.requestedDurationSeconds + 60))
        while !["saved", "failed", "interrupted"].contains(state.state) {
            if clock.now >= deadline {
                throw ControlFailure("WAIT_TIMEOUT", "Query recording \(state.recordingID.uuidString) for its current state.")
            }
            try await Task.sleep(for: .milliseconds(250))
            let response = try await client.request(ControlRequest(command: .recording, id: state.recordingID))
            guard let recording = response.recording else { throw invalidResponse }
            state = recording
        }
        return state
    }

    private static func wait(for initial: ControlExport, client: ControlClient) async throws -> ControlExport {
        var state = initial
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(180))
        while state.state == "exporting" {
            if clock.now >= deadline {
                throw ControlFailure("WAIT_TIMEOUT", "Query export-status \(state.jobID.uuidString) for its current state.")
            }
            try await Task.sleep(for: .milliseconds(250))
            let response = try await client.request(ControlRequest(command: .exportStatus, id: state.jobID))
            guard let job = response.export else { throw invalidResponse }
            state = job
        }
        return state
    }

    private static var invalidResponse: ControlFailure {
        ControlFailure("INVALID_RESPONSE", "Kap2 returned an unexpected response.")
    }

    private static func parseID(_ value: String?) throws -> UUID {
        guard let value, let id = UUID(uuidString: value) else {
            throw ControlFailure("INVALID_ARGUMENTS", "A valid UUID is required.")
        }
        return id
    }

    private static func parseDuration(_ value: String?) throws -> Int {
        guard let value, let seconds = Int(value.hasSuffix("s") ? String(value.dropLast()) : value),
              (1...60).contains(seconds) else {
            throw ControlFailure("INVALID_ARGUMENTS", "Use --duration with 1 to 60 whole seconds, for example 15s.")
        }
        return seconds
    }

    private static func parseMilliseconds(_ value: String) throws -> Int {
        guard let milliseconds = Int(value), milliseconds >= 0 else {
            throw ControlFailure("INVALID_ARGUMENTS", "Use nonnegative whole milliseconds for the trim range.")
        }
        return milliseconds
    }

    private static func write<T: Encodable>(_ value: T, to stream: FileHandle = .standardOutput) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var bytes = try encoder.encode(value)
        bytes.append(10)
        try stream.write(contentsOf: bytes)
    }
}

private struct Options {
    var arguments: [String]

    mutating func takeFlag(_ name: String) -> Bool {
        guard let index = arguments.firstIndex(of: name) else { return false }
        arguments.remove(at: index)
        return true
    }

    mutating func take(_ name: String) throws -> String? {
        guard let index = arguments.firstIndex(of: name) else { return nil }
        guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") else {
            throw ControlFailure("INVALID_ARGUMENTS", "Provide a value for \(name).")
        }
        let value = arguments[index + 1]
        arguments.removeSubrange(index...index + 1)
        return value
    }

    func finish() throws {
        guard arguments.isEmpty else {
            throw ControlFailure("INVALID_ARGUMENTS", "Unexpected arguments. Run kap2 --help.")
        }
    }
}
