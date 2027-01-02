// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BudgetKit",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "BudgetKit", targets: ["BudgetKit"])],
    dependencies: [.package(path: "/home/user/pt/r4/swarm")],
    targets: [
        // Agents and the tools they use. The app, the tests and a server share this.
        .target(name: "BudgetKit", dependencies: [.product(name: "Swarm", package: "swarm")]),
        // The commands: swift run agents help
        .executableTarget(name: "agents", dependencies: ["BudgetKit", .product(name: "SwarmCommands", package: "swarm"), .product(name: "SwarmApple", package: "swarm"), .product(name: "SwarmTesting", package: "swarm")]),
        .testTarget(name: "BudgetKitTests", dependencies: ["BudgetKit", .product(name: "SwarmTesting", package: "swarm")]),
    ]
)
