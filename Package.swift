// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VoiceHatch",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "VoiceHatch", targets: ["VoiceHatchApp"]),
        .executable(name: "VoiceHatchCLI", targets: ["VoiceHatchCLI"]),
        .library(name: "VoiceHatchCore", targets: ["VoiceHatchCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.0.2"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.15.4")
    ],
    targets: [
        .target(
            name: "VoiceHatchCore",
            dependencies: [.product(name: "Yams", package: "Yams"), .product(name: "FluidAudio", package: "FluidAudio")],
            resources: [.copy("Defaults")]
        ),
        .executableTarget(name: "VoiceHatchApp", dependencies: ["VoiceHatchCore"]),
        .executableTarget(name: "VoiceHatchCLI", dependencies: ["VoiceHatchCore"]),
        .executableTarget(name: "VoiceHatchChecks", dependencies: ["VoiceHatchCore"], path: "Tests/VoiceHatchCoreTests")
    ],
    swiftLanguageModes: [.v5]
)
