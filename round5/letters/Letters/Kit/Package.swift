// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LettersKit",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "LettersKit", targets: ["LettersKit"])],
    dependencies: [.package(path: "/home/user/pt/r5/swarm")],
    targets: [
        // Agents and the tools they use. The app, the tests and a server share this.
        .target(name: "LettersKit", dependencies: [.product(name: "Swarm", package: "swarm")]),
        // The commands: swift run agents help
        .executableTarget(name: "agents", dependencies: ["LettersKit", .product(name: "SwarmCommands", package: "swarm"), .product(name: "SwarmApple", package: "swarm")]),
        .testTarget(name: "LettersKitTests", dependencies: ["LettersKit", .product(name: "SwarmTesting", package: "swarm")]),
    ]
)
