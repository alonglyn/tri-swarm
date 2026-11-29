// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TriSwarmBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "TriSwarmBar", targets: ["TriSwarmBar"])
    ],
    targets: [
        .executableTarget(
            name: "TriSwarmBar",
            path: "Sources/TriSwarmBar",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
