// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SpeedateCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SpeedateCore", targets: ["SpeedateCore"]),
        .executable(name: "parsecheck", targets: ["parsecheck"]),
    ],
    targets: [
        .target(name: "SpeedateCore"),
        // Runs the phrase table in tests/parser-cases.txt against a fixed "now".
        .target(name: "SpeedateCases", dependencies: ["SpeedateCore"]),
        .executableTarget(name: "parsecheck", dependencies: ["SpeedateCases"]),
        .testTarget(name: "SpeedateCoreTests", dependencies: ["SpeedateCore", "SpeedateCases"]),
    ]
)
