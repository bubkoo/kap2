// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Kap2Control",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1")
    ],
    targets: [
        .executableTarget(name: "kap2ctl", dependencies: [.product(name: "MCP", package: "swift-sdk")],
                          path: ".", sources: ["ControlProtocol.swift", "ControlSocket.swift", "Kap2CLI.swift", "Kap2MCP.swift"])
    ]
)
