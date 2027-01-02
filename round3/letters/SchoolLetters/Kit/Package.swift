// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SchoolLettersKit",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "SchoolLettersKit", targets: ["SchoolLettersKit"])],
    dependencies: [.package(path: "/home/user/pt/r3/swarm")],
    targets: [
        // Agents and the tools they use. The app, the tests and a server share this.
        .target(name: "SchoolLettersKit", dependencies: [.product(name: "Swarm", package: "swarm")]),
        // The commands: swift run agents help
        .executableTarget(name: "agents", dependencies: ["SchoolLettersKit", .product(name: "SwarmCommands", package: "swarm"), .product(name: "SwarmApple", package: "swarm")]),
        .testTarget(name: "SchoolLettersKitTests", dependencies: ["SchoolLettersKit", .product(name: "SwarmTesting", package: "swarm")]),
    ]
)
