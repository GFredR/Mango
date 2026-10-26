import Foundation

/// QEMU 可执行文件定位
enum QemuLocator {
    static let binaryName = "qemu-system-x86_64"
    /// Homebrew 默认 bin 目录 + UTM.app 自带的 QEMU（Intel 无 bottle 时的现实来源）
    static let fixedDirectories = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/Applications/UTM.app/Contents/MacOS",
        NSHomeDirectory() + "/Applications/UTM.app/Contents/MacOS"
    ]

    /// 依次探测固定目录与 PATH；全部未命中返回 nil。
    /// 纯函数（依赖注入 fileExists / pathEnv），可单测。
    static func locate(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                       pathEnv: String? = ProcessInfo.processInfo.environment["PATH"]) -> String? {
        for dir in fixedDirectories {
            let candidate = dir + "/" + binaryName
            if fileExists(candidate) { return candidate }
        }
        if let pathEnv {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/\(binaryName)"
                if fileExists(candidate) { return candidate }
            }
        }
        return nil
    }
}
