// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SpeedateCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SpeedateCore", targets: ["SpeedateCore"]),
        .executable(name: "parsecheck", targets: ["parsecheck"]),
        .executable(name: "capturecheck", targets: ["capturecheck"]),
        .executable(name: "syllabuscheck", targets: ["syllabuscheck"]),
    ],
    targets: [
        .target(name: "SpeedateCore"),
        // Runs the phrase table in tests/parser-cases.txt against a fixed "now".
        .target(name: "SpeedateCases", dependencies: ["SpeedateCore"]),
        .executableTarget(name: "parsecheck", dependencies: ["SpeedateCases"]),
        // Stand-in screenshots of tests/capture-cases.txt read with real text recognition, plus tests/private-fixtures/.
        .executableTarget(name: "capturecheck", dependencies: ["SpeedateCases"]),
        // The made-up syllabi in tests/syllabi, field by field (fails only if a fully-right one slips).
        .executableTarget(name: "syllabuscheck", dependencies: ["SpeedateCore"]),
        .testTarget(name: "SpeedateCoreTests", dependencies: ["SpeedateCore", "SpeedateCases"]),
    ]
)
