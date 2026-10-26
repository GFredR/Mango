// swift-tools-version:5.9
import PackageDescription

// 与 Mango.xcodeproj 共用同一份 Sources/ 与 Tests/，且同为单模块布局：
// executable target 的 path 显式指到 Sources/，把 Mango/ 与 MangoCore/ 两棵子目录
// 一起编进 Mango 模块（与 Xcode 里 App target 直接同步整个 Sources/ 一致）。
// 日常开发用 Xcode 打开 Mango.xcodeproj；命令行验证跑 Scripts/verify.sh。
let package = Package(
    name: "Mango",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "Mango",
            path: "Sources"
        ),
        .testTarget(
            name: "MangoTests",
            dependencies: ["Mango"]
        )
    ]
)
