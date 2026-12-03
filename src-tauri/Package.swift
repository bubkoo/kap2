// swift-tools-version: 6.0
import Foundation
import PackageDescription

let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let generatedDirectories = ["target", "gen"].filter {
    FileManager.default.fileExists(atPath: packageDirectory.appending(path: $0).path)
}

let package = Package(
    name: "Kap2NativeTests",
    platforms: [.macOS(.v15)],
    targets: [
        .target(
            name: "Kap2Native",
            path: ".",
            exclude: ["capabilities", "icons", "resources", "src", "tests", "build.rs",
                      "Cargo.toml", "Cargo.lock", "Entitlements.plist", "Info.plist", "tauri.conf.json",
                      "control/Package.swift", "control/Package.resolved", "control/ControlClient.swift",
                      "control/ControlCommands.swift", "control/Kap2CLI.swift", "control/Kap2MCP.swift"] + generatedDirectories,
            sources: ["native", "control/ControlProtocol.swift", "control/ControlSocket.swift"]
        ),
        .testTarget(name: "Kap2RecordingTests", dependencies: ["Kap2Native"], path: "tests"),
    ]
)
