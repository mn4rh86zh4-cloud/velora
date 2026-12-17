// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Velora",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "VeloraCore",
            targets: ["VeloraCore"]
        ),
        .executable(
            name: "VeloraBench",
            targets: ["VeloraBench"]
        )
    ],
    targets: [
        .target(
            name: "VeloraCore",
            path: "Sources/VeloraCore"
        ),
        .executableTarget(
            name: "VeloraBench",
            dependencies: ["VeloraCore"],
            path: "Sources/VeloraBench"
        ),
        .testTarget(
            name: "VeloraCoreTests",
            dependencies: ["VeloraCore"],
            path: "Tests/VeloraCoreTests"
        )
    ]
)
