import Foundation
import Logging
import MCP

enum Kap2MCP {
    static func serve(_ client: ControlClient) async throws {
        let server = Server(name: "Kap2", version: "0.1.0", capabilities: .init(tools: .init()))
        await server.withMethodHandler(ListTools.self) { _ in
            ListTools.Result(tools: Command.allCases.map(\.tool))
        }
        await server.withMethodHandler(CallTool.self) { call in
            do {
                guard let command = Command(rawValue: call.name) else {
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

    private enum Command: String, CaseIterable {
        case targets = "kap2_list_windows"
        case record = "kap2_start_recording"
        case recording = "kap2_get_recording"
        case stop = "kap2_stop_recording"
        case export = "kap2_export_asset"
        case exportStatus = "kap2_get_export"
        case cancelExport = "kap2_cancel_export"

        var tool: Tool {
            let uuid: Value = ["type": "string", "format": "uuid"]
            return switch self {
            case .targets:
                definition("List available local windows and their recording target IDs.")
            case .record:
                definition("Start a timed window recording. Query kap2_get_recording for the saved MP4.",
                           ["target_id": uuid, "duration_seconds": ["type": "integer", "minimum": 1, "maximum": 60],
                            "request_id": uuid], required: ["target_id", "duration_seconds"])
            case .recording:
                definition("Get recording state and the asset ID and local MP4 path when saved.",
                           ["recording_id": uuid], required: ["recording_id"])
            case .stop:
                definition("Stop the specified agent recording and save its captured footage.",
                           ["recording_id": uuid], required: ["recording_id"])
            case .export:
                definition("Export a recorded asset to MP4 or GIF. Query kap2_get_export for the result.",
                           ["asset_id": uuid, "format": ["type": "string", "enum": ["mp4", "gif"]],
                            "start_ms": ["type": "integer", "minimum": 0, "default": 0],
                            "end_ms": ["type": "integer", "minimum": 1], "request_id": uuid],
                           required: ["asset_id", "format"])
            case .exportStatus:
                definition("Get export state and the local file path when complete.", ["job_id": uuid], required: ["job_id"])
            case .cancelExport:
                definition("Cancel the specified active agent export.", ["job_id": uuid], required: ["job_id"])
            }
        }

        private func definition(_ description: String, _ properties: [String: Value] = [:], required: [String] = []) -> Tool {
            Tool(name: rawValue, description: description,
                 inputSchema: ["type": "object", "properties": .object(properties),
                               "required": .array(required.map(Value.string)), "additionalProperties": false])
        }

        func request(_ arguments: [String: Value]) throws -> ControlRequest {
            switch self {
            case .targets:
                return ControlRequest(command: .targets)
            case .record:
                return ControlRequest(command: .record, id: try optionalID("request_id", in: arguments) ?? UUID(),
                                      targetID: try id("target_id", in: arguments),
                                      durationSeconds: try integer("duration_seconds", in: arguments))
            case .recording, .stop:
                return ControlRequest(command: self == .recording ? .recording : .stop,
                                      id: try id("recording_id", in: arguments))
            case .export:
                guard case .string(let rawFormat)? = arguments["format"],
                      let format = ControlExportOptions.Format(rawValue: rawFormat) else {
                    throw ControlFailure("INVALID_ARGUMENTS", "format must be mp4 or gif.")
                }
                let options = ControlExportOptions(assetID: try id("asset_id", in: arguments), format: format,
                                                   startMS: try optionalInteger("start_ms", in: arguments) ?? 0,
                                                   endMS: try optionalInteger("end_ms", in: arguments))
                return ControlRequest(command: .export, id: try optionalID("request_id", in: arguments) ?? UUID(),
                                      exportOptions: options)
            case .exportStatus, .cancelExport:
                return ControlRequest(command: self == .exportStatus ? .exportStatus : .cancelExport,
                                      id: try id("job_id", in: arguments))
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
