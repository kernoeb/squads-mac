// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SquadsMac",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "SquadsMac", path: "Sources/SquadsMac"),
        .testTarget(
            name: "SquadsMacTests",
            dependencies: ["SquadsMac"],
            path: "Tests/SquadsMacTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
