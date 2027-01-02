// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Shop",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "Shop", targets: ["Shop"])],
    dependencies: [
        .package(name: "Swarm", path: "../.."),
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.27.0"),
    ],
    targets: [
        .target(name: "Shop", dependencies: ["Swarm"]),
        .executableTarget(name: "server", dependencies: [
            "Shop",
            .product(name: "SwarmServer", package: "Swarm"),
            .product(name: "SwarmCommands", package: "Swarm"),
            .product(name: "PostgresNIO", package: "postgres-nio"),
        ]),
        .testTarget(name: "ShopTests", dependencies: ["Shop", .product(name: "SwarmTesting", package: "Swarm")]),
    ]
)
