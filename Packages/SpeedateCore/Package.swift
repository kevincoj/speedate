// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SpeedateCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SpeedateCore", targets: ["SpeedateCore"]),
    ],
    targets: [
        .target(name: "SpeedateCore"),
        .testTarget(name: "SpeedateCoreTests", dependencies: ["SpeedateCore"]),
    ]
)
