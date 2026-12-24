// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ChatScreen",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ChatScreen", targets: ["ChatScreen"]),
    ],
    dependencies: [
        .package(name: "Swarm", path: "../../"),
    ],
    targets: [
        .target(
            name: "ChatScreen",
            dependencies: [
                .product(name: "Swarm", package: "Swarm"),
            ]
        ),
        .testTarget(
            name: "ChatScreenTests",
            dependencies: [
                "ChatScreen",
                .product(name: "Swarm", package: "Swarm"),
                .product(name: "SwarmTesting", package: "Swarm"),
            ]
        ),
    ]
)
