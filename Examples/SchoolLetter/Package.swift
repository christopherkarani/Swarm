// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SchoolLetter",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "SchoolLetter", targets: ["SchoolLetter"])],
    dependencies: [
        .package(name: "Swarm", path: "../.."),
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.27.0"),
    ],
    targets: [
        .target(name: "SchoolLetter", dependencies: ["Swarm"]),
        .executableTarget(name: "server", dependencies: [
            "SchoolLetter",
            .product(name: "SwarmServer", package: "Swarm"),
            .product(name: "SwarmCommands", package: "Swarm"),
            .product(name: "PostgresNIO", package: "postgres-nio"),
        ]),
        .executableTarget(name: "mac", dependencies: [
            "SchoolLetter",
            .product(name: "SwarmApple", package: "Swarm"),
            .product(name: "SwarmCommands", package: "Swarm"),
        ]),
        .testTarget(name: "SchoolLetterTests", dependencies: ["SchoolLetter", .product(name: "SwarmTesting", package: "Swarm")]),
    ]
)
