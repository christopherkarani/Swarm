// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MemosKit",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "MemosKit", targets: ["MemosKit"])],
    dependencies: [.package(path: "/home/user/pt/r4/swarm")],
    targets: [
        // Agents and the tools they use. The app, the tests and a server share this.
        .target(name: "MemosKit", dependencies: [.product(name: "Swarm", package: "swarm")]),
        // The commands: swift run agents help
        .executableTarget(name: "agents", dependencies: ["MemosKit", .product(name: "SwarmCommands", package: "swarm"), .product(name: "SwarmTesting", package: "swarm"), .product(name: "SwarmApple", package: "swarm")]),
        .testTarget(name: "MemosKitTests", dependencies: ["MemosKit", .product(name: "SwarmTesting", package: "swarm")]),
    ]
)
