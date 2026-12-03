// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TrafficJam",
    platforms: [.macOS(.v10_15)],
    products: [
        .library(name: "TrafficJam", targets: ["TrafficJam"]),
        .executable(name: "TrafficJamDemo", targets: ["TrafficJamDemo"]),
    ],
    targets: [
        .target(name: "TrafficJam"),
        .executableTarget(name: "TrafficJamDemo", dependencies: ["TrafficJam"]),
    ]
)
