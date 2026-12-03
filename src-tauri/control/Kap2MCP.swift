import Foundation
import Logging
import MCP

enum Kap2MCP {
    static func serve(_ client: ControlClient) async throws {
        let commands = ControlRequest.Command.allCases
        let tools = commands.map { $0.definition.mcp }
        let commandsByTool = Dictionary(uniqueKeysWithValues: zip(tools.map(\.name), commands))
        let server = Server(name: "Kap2", version: "0.1.0", capabilities: .init(tools: .init()))
        await server.withMethodHandler(ListTools.self) { _ in
            ListTools.Result(tools: tools)
        }
        await server.withMethodHandler(CallTool.self) { call in
            do {
                guard let command = commandsByTool[call.name] else {
                    throw ControlFailure("UNKNOWN_TOOL", "Unknown Kap2 tool.")
                }
                let request = try command.request(call.arguments ?? [:])
                return try result(await client.request(request))
            } catch let failure as ControlFailure {
                return try result(ControlResponse(error: failure))
            } catch {
                return try result(ControlResponse(error: ControlFailure("OPERATION_FAILED", error.localizedDescription)))
            }
        }
        try await server.start(transport: Kap2StdioTransport())
        await server.waitUntilCompleted()
    }

    private static func result(_ response: ControlResponse) throws -> CallTool.Result {
        let data = try JSONEncoder().encode(response)
        let structure: Value? = try JSONDecoder().decode(Value.self, from: data)
        return CallTool.Result(content: [.text(text: String(decoding: data, as: UTF8.self), annotations: nil, _meta: nil)],
                               structuredContent: structure,
                               isError: response.error != nil)
    }
}

private extension ControlRequest.Command {
    func request(_ arguments: [String: Value]) throws -> ControlRequest {
        switch self {
        case .targets:
            return ControlRequest(command: self)
        case .record:
            return ControlRequest(command: self, id: try optionalID("request_id", in: arguments) ?? UUID(),
                                  targetID: try id("target_id", in: arguments),
                                  durationSeconds: try integer("duration_seconds", in: arguments))
        case .recording, .stop:
            return ControlRequest(command: self, id: try id("recording_id", in: arguments))
        case .export:
            guard case .string(let rawFormat)? = arguments["format"],
                  let format = ControlExportOptions.Format(rawValue: rawFormat) else {
                throw ControlFailure("INVALID_ARGUMENTS", "format must be mp4 or gif.")
            }
            let options = ControlExportOptions(assetID: try id("asset_id", in: arguments), format: format,
                                               startMS: try optionalInteger("start_ms", in: arguments) ?? 0,
                                               endMS: try optionalInteger("end_ms", in: arguments))
            return ControlRequest(command: self, id: try optionalID("request_id", in: arguments) ?? UUID(),
                                  exportOptions: options)
        case .exportStatus, .cancelExport:
            return ControlRequest(command: self, id: try id("job_id", in: arguments))
        }
    }

    private func id(_ name: String, in arguments: [String: Value]) throws -> UUID {
        guard case .string(let text)? = arguments[name], let id = UUID(uuidString: text) else {
            throw ControlFailure("INVALID_ARGUMENTS", "\(name) must be a UUID.")
        }
        return id
    }

    private func optionalID(_ name: String, in arguments: [String: Value]) throws -> UUID? {
        arguments[name] == nil ? nil : try id(name, in: arguments)
    }

    private func integer(_ name: String, in arguments: [String: Value]) throws -> Int {
        guard case .int(let value)? = arguments[name] else {
            throw ControlFailure("INVALID_ARGUMENTS", "\(name) must be an integer.")
        }
        return value
    }

    private func optionalInteger(_ name: String, in arguments: [String: Value]) throws -> Int? {
        arguments[name] == nil ? nil : try integer(name, in: arguments)
    }
}

private actor Kap2StdioTransport: Transport {
    private let stdio = StdioTransport()
    nonisolated var logger: Logger { stdio.logger }

    func connect() async throws { try await stdio.connect() }
    func disconnect() async { await stdio.disconnect() }
    func send(_ data: Data) async throws { try await stdio.send(data) }

    func receive() -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let reader = Task {
                do {
                    for try await data in await stdio.receive() {
                        continuation.yield(Self.compatibleInitialize(data))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
    }

    private static func compatibleInitialize(_ data: Data) -> Data {
        guard var message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              message["jsonrpc"] as? String == "2.0",
              message["method"] as? String == Initialize.name,
              message["id"] != nil,
              var params = message["params"] as? [String: Any],
              var capabilities = params["capabilities"] as? [String: Any],
              let experimental = capabilities["experimental"] as? [String: Any] else { return data }

        // SDK 0.12.1 requires strings here. Kap2 only negotiates standard capabilities.
        let supported = experimental.compactMapValues { $0 as? String }
        guard supported.count != experimental.count else { return data }
        capabilities["experimental"] = supported
        params["capabilities"] = capabilities
        message["params"] = params
        return (try? JSONSerialization.data(withJSONObject: message)) ?? data
    }
}
