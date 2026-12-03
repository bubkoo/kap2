import Foundation
import MCP

struct ControlCommandDefinition: Encodable {
    let command: String
    let usage: String
    let mcp: Tool
}

struct ControlSchema: Encodable {
    let schemaVersion = 1
    let commands = ControlRequest.Command.allCases.map(\.definition)

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case commands
    }
}

extension ControlRequest.Command {
    var cliName: String { rawValue.replacingOccurrences(of: "_", with: "-") }

    var definition: ControlCommandDefinition {
        let uuid: Value = ["type": "string", "format": "uuid"]
        switch self {
        case .targets:
            return define("[--json]", tool: "kap2_list_windows",
                          "List available local windows and their recording target IDs.")
        case .record:
            let duration = ControlRequest.recordingDurationSeconds
            return define("--target TARGET_ID --duration 15s [--request-id UUID] [--wait | --no-wait] [--json]",
                          tool: "kap2_start_recording",
                          "Start a timed window recording. Query kap2_get_recording for the saved MP4.",
                          properties: ["target_id": uuid, "request_id": uuid,
                                       "duration_seconds": ["type": "integer", "minimum": .int(duration.lowerBound),
                                                            "maximum": .int(duration.upperBound)]],
                          required: ["target_id", "duration_seconds"])
        case .recording:
            return define("RECORDING_ID [--json]", tool: "kap2_get_recording",
                          "Get recording state and the asset ID and local MP4 path when saved.",
                          properties: ["recording_id": uuid], required: ["recording_id"])
        case .stop:
            return define("RECORDING_ID [--json]", tool: "kap2_stop_recording",
                          "Stop the specified agent recording and save its captured footage.",
                          properties: ["recording_id": uuid], required: ["recording_id"])
        case .export:
            let formats = ControlExportOptions.Format.allCases.map(\.rawValue)
            let usage = "--asset ASSET_ID --format \(formats.joined(separator: "|")) [--start-ms MS] [--end-ms MS] " +
                "[--request-id UUID] [--wait | --no-wait] [--json]"
            return define(usage, tool: "kap2_export_asset",
                          "Export a recorded asset to MP4 or GIF. Query kap2_get_export for the result.",
                          properties: ["asset_id": uuid, "request_id": uuid,
                                       "format": ["type": "string", "enum": .array(formats.map(Value.string))],
                                       "start_ms": ["type": "integer", "minimum": 0, "default": 0],
                                       "end_ms": ["type": "integer", "minimum": 1]],
                          required: ["asset_id", "format"])
        case .exportStatus:
            return define("JOB_ID [--json]", tool: "kap2_get_export",
                          "Get export state and the local file path when complete.",
                          properties: ["job_id": uuid], required: ["job_id"])
        case .cancelExport:
            return define("JOB_ID [--json]", tool: "kap2_cancel_export",
                          "Cancel the specified active agent export.",
                          properties: ["job_id": uuid], required: ["job_id"])
        }
    }

    private func define(_ arguments: String, tool name: String, _ description: String,
                        properties: [String: Value] = [:], required: [String] = []) -> ControlCommandDefinition {
        let tool = Tool(name: name, description: description,
                        inputSchema: ["type": "object", "properties": .object(properties),
                                      "required": .array(required.map(Value.string)), "additionalProperties": false])
        return ControlCommandDefinition(command: cliName, usage: "kap2 \(cliName) \(arguments)", mcp: tool)
    }
}
