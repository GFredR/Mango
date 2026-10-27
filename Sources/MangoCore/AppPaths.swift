import Foundation

/// 应用数据目录约定（App Support/Mango/ 下）
enum AppPaths {
    static var baseDirectory: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("Mango", isDirectory: true)
    }

    /// Android-x86 / BlissOS 的 ISO 镜像目录
    static var imagesDirectory: URL {
        baseDirectory.appendingPathComponent("images", isDirectory: true)
    }

    /// 内置浏览器下载落盘目录
    static var downloadsDirectory: URL {
        baseDirectory.appendingPathComponent("Downloads", isDirectory: true)
    }

    /// 持久化系统盘（首次启动自动安装 Android-x86 到这里；存在 = 已安装）
    static var systemDiskURL: URL {
        baseDirectory.appendingPathComponent("android.qcow2")
    }

    /// 串口 socket 路径（安装驱动 / guest 命令通道共用）
    static var consoleSocketPath: String {
        baseDirectory.appendingPathComponent("console.sock").path
    }

    static func ensureDirectories() {
        for dir in [baseDirectory, imagesDirectory, downloadsDirectory] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// 中文输入法 APK 的缓存位置（首次使用时从 GitHub 下载）
    static var imeApkURL: URL {
        baseDirectory.appendingPathComponent("trime.apk")
    }
}
