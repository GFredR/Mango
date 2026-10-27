import Foundation

/// QEMU 可执行文件定位
enum QemuLocator {
    static let binaryName = "qemu-system-x86_64"
    /// 探测顺序：Homebrew(ARM/Intel) → MacPorts(/opt/local) → UTM 自带 → PATH
    /// ⚠️ UTM 4/5 均已把 QEMU 封装为动态库（不可直接执行），仅作历史候选保留
    static let fixedDirectories = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/opt/local/bin",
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
