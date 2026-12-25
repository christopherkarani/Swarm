// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "CodeReviewer",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(name: "Swarm", path: "../../")
    ],
    targets: [
        .executableTarget(
            name: "CodeReviewer",
            dependencies: [
                .product(name: "Swarm", package: "Swarm")
            ]
        ),
        .testTarget(
            name: "CodeReviewerTests",
            dependencies: [
                .target(name: "CodeReviewer"),
            ]
        )
    ]
)
