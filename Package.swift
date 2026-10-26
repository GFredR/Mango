// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Mango",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        // 纯逻辑层：可单测、无 UI 依赖
        .target(name: "MangoCore"),
        // SwiftUI 应用壳
        .executableTarget(
            name: "Mango",
            dependencies: ["MangoCore"]
        ),
        .testTarget(
            name: "MangoCoreTests",
            dependencies: ["MangoCore"]
        )
    ]
)
