import Darwin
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
