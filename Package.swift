// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "JustSpeak",
    platforms: [
        .macOS("26.0"),
    ],
    products: [
        .library(name: "JustSpeakCore", targets: ["JustSpeakCore"]),
        .executable(name: "JustSpeak", targets: ["JustSpeak"]),
        .executable(name: "justspeak-bench", targets: ["JustSpeakBench"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.0"),
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            exact: "0.18.8",
            traits: ["NemoTextProcessing"]
        ),
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "1.2.0"),
    ],
    targets: [
        .target(
            name: "JustSpeakCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "WhisperKit", package: "WhisperKit"),
            ],
            path: "Core/Sources/JustSpeakCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "JustSpeak",
            dependencies: [
                "JustSpeakCore",
            ],
            path: "App",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "JustSpeakBench",
            dependencies: ["JustSpeakCore"],
            path: "Bench/Sources/JustSpeakBench",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "JustSpeakCoreTests",
            dependencies: ["JustSpeakCore"],
            path: "Core/Tests/JustSpeakCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
