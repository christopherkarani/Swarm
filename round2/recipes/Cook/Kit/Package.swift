// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CookKit",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "CookKit", targets: ["CookKit"])],
    dependencies: [.package(path: "/home/user/pt/r2/swarm")],
    targets: [
        // Agents and the tools they use. The app, the tests and a server share this.
        .target(name: "CookKit", dependencies: [.product(name: "Swarm", package: "swarm")]),
        // The commands: swift run agents help
        .executableTarget(name: "agents", dependencies: ["CookKit", .product(name: "SwarmCommands", package: "swarm")]),
        .testTarget(name: "CookKitTests", dependencies: ["CookKit", .product(name: "SwarmTesting", package: "swarm")]),
    ]
)
