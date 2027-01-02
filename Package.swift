// swift-tools-version: 6.2
import CompilerPluginSupport
import PackageDescription

let package = Package(
    name: "Swarm",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        // Write agents, and run them anywhere. Needs only Foundation.
        .library(name: "Swarm", targets: ["Swarm"]),
        // Apple's model on the device. Empty on Linux.
        .library(name: "SwarmApple", targets: ["SwarmApple"]),
        // Scripted models and recorded tools, so agents are tested without a model.
        .library(name: "SwarmTesting", targets: ["SwarmTesting"]),
        // Runs shared by several Linux servers: Postgres storage, a worker, clean shutdown.
        .library(name: "SwarmServer", targets: ["SwarmServer"]),
        // Chat agents on Telegram.
        .library(name: "SwarmBots", targets: ["SwarmBots"]),
        // `check`, `run`, `why`, `replay` and `mcp` for your own agents.
        .library(name: "SwarmCommands", targets: ["SwarmCommands"]),
        // `swift run swarm-cli new MyAgent`
        .executable(name: "swarm-cli", targets: ["swarm-cli"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", "602.0.0"..<"700.0.0"),
        // Fetched only by packages that use SwarmServer.
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.27.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.6.0"),
        // Fetched only by packages that use SwarmBots. PostgresNIO needs them too.
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.29.0"),
    ],
    targets: [
        .macro(name: "SwarmMacros", dependencies: [
            .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
            .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
        ]),
        .target(name: "Swarm", dependencies: ["SwarmMacros"]),
        .target(name: "SwarmApple", dependencies: ["Swarm"]),
        .target(name: "SwarmTesting", dependencies: ["Swarm"]),
        .target(name: "SwarmServer", dependencies: [
            "Swarm",
            .product(name: "PostgresNIO", package: "postgres-nio"),
            .product(name: "Logging", package: "swift-log"),
        ]),
        .target(name: "SwarmBots", dependencies: [
            "Swarm", "SwarmServer",
            .product(name: "Logging", package: "swift-log"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOHTTP1", package: "swift-nio"),
            .product(name: "NIOWebSocket", package: "swift-nio"),
            .product(name: "NIOFoundationCompat", package: "swift-nio"),
            .product(name: "NIOSSL", package: "swift-nio-ssl"),
        ]),
        .target(name: "SwarmCommands", dependencies: ["Swarm", "SwarmTesting"]),
        .executableTarget(name: "swarm-cli", dependencies: ["SwarmCommands"], path: "Sources/SwarmCLI"),
        .testTarget(name: "SwarmTests", dependencies: ["Swarm", "SwarmTesting", "SwarmCommands"]),
        .testTarget(name: "SwarmAppleTests", dependencies: ["SwarmApple", "SwarmTesting"]),
        .testTarget(name: "SwarmServerTests", dependencies: ["Swarm", "SwarmServer", "SwarmTesting"]),
        .testTarget(name: "SwarmBotsTests", dependencies: ["Swarm", "SwarmBots", "SwarmTesting", .product(name: "NIOWebSocket", package: "swift-nio")]),
    ]
)
