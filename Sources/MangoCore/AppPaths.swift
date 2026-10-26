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

    static func ensureDirectories() {
        for dir in [baseDirectory, imagesDirectory, downloadsDirectory] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
