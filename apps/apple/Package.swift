// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "CommandCenterApple",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "CommandCenterCore", targets: ["CommandCenterCore"]),
    ],
    targets: [
        .target(name: "CommandCenterCore"),
        .testTarget(name: "CommandCenterCoreTests", dependencies: ["CommandCenterCore"]),
    ]
)
