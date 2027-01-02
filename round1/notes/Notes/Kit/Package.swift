// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "NotesKit",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "NotesKit", targets: ["NotesKit"])],
    // The copy of Swarm lies beside the `notes` folder. Notes.xcodeproj has the same place, as ../../swarm.
    dependencies: [.package(path: "../../../swarm")],
    targets: [
        // The agent, its tools, the notes and everything the screens show. The app and the tests share this.
        .target(name: "NotesKit", dependencies: [.product(name: "Swarm", package: "swarm")]),
        // The commands: swift run agents help
        .executableTarget(name: "agents", dependencies: ["NotesKit", .product(name: "SwarmCommands", package: "swarm")]),
        .testTarget(name: "NotesKitTests", dependencies: ["NotesKit", .product(name: "SwarmTesting", package: "swarm")]),
    ]
)
