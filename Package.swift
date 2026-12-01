// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClaudeAmpel",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "AmpelCore"),
        .executableTarget(
            name: "Ampel",
            dependencies: ["AmpelCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "AmpelCoreTests", dependencies: ["AmpelCore"]),
    ]
)
