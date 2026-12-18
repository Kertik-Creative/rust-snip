// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MacSnip",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "MacSnipCore", targets: ["MacSnipCore"]),
        .executable(name: "MacSnip", targets: ["MacSnipApp"]),
    ],
    targets: [
        .target(
            name: "MacSnipCore",
            path: "Sources/MacSnipCore"
        ),
        .executableTarget(
            name: "MacSnipApp",
            dependencies: ["MacSnipCore"],
            path: "Sources/MacSnipApp"
        ),
        .executableTarget(
            name: "MacSnipSelfTest",
            dependencies: ["MacSnipCore"],
            path: "Tests/MacSnipTests"
        ),
    ]
)
