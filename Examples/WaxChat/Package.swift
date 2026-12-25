// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "WaxChat",
    platforms: [.macOS(.v26)],
    dependencies: [
        // WaxMemory + WebSearchTool require Integrations.
        .package(name: "Swarm", path: "../../", traits: ["Integrations"]),
    ],
    targets: [
        .target(
            name: "WaxChatCore",
            dependencies: [
                .product(name: "Swarm", package: "Swarm"),
            ]
        ),
        .executableTarget(
            name: "WaxChat",
            dependencies: [
                "WaxChatCore",
                .product(name: "Swarm", package: "Swarm"),
            ]
        ),
        .testTarget(
            name: "WaxChatCoreTests",
            dependencies: [
                "WaxChatCore",
                .product(name: "Swarm", package: "Swarm"),
            ]
        ),
    ]
)
