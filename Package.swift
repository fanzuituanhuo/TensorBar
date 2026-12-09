// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TensorBar",
    platforms: [
        .macOS("26.4")
    ],
    products: [
        .library(name: "TensorBarCore", targets: ["TensorBarCore"]),
        .executable(name: "TensorBar", targets: ["TensorBar"])
    ],
    targets: [
        .target(
            name: "TensorBarCore",
            path: "Sources/TensorBarCore"
        ),
        .executableTarget(
            name: "TensorBar",
            dependencies: ["TensorBarCore"],
            path: "Sources/TensorBar"
        ),
        .testTarget(
            name: "TensorBarCoreTests",
            dependencies: ["TensorBarCore"],
            path: "Tests/TensorBarCoreTests"
        )
    ]
)
