// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Kap2Control",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Kap2Control", type: .static, targets: ["Kap2Control"])
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0")
    ],
    targets: [
        .target(
            name: "Kap2Control",
            dependencies: [
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "Logging", package: "swift-log")
            ],
            path: ".",
            sources: ["ControlClient.swift", "ControlCommands.swift", "ControlProtocol.swift",
                      "ControlSocket.swift", "Kap2CLI.swift", "Kap2MCP.swift"]
        )
    ]
)
