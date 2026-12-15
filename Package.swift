// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Heard",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "Heard", targets: ["Heard"]),
        .executable(name: "seen", targets: ["seen-cli"])
    ],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.4"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0")
    ],
    targets: [
        .target(
            name: "SeenKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "seen-cli",
            dependencies: [
                "SeenKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "HeardCore",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                "SeenKit"
            ],
            path: "Sources/HeardCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Heard",
            dependencies: ["HeardCore"],
            path: "Sources/Heard",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "HeardTests",
            dependencies: ["HeardCore", "SeenKit"],
            path: "Tests/HeardTests",
            resources: [
                .copy("Fixtures")
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "SeenTests",
            dependencies: ["SeenKit"],
            path: "Tests/SeenTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
