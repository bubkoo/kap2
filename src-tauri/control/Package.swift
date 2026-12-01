// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Kap2Control",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Kap2Control", type: .static, targets: ["Kap2Control"])
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1")
    ],
    targets: [
        .target(name: "Kap2Control", dependencies: [.product(name: "MCP", package: "swift-sdk")],
                path: ".", sources: ["ControlProtocol.swift", "ControlSocket.swift", "Kap2CLI.swift", "Kap2MCP.swift"])
    ]
)
