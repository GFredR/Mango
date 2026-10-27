import Foundation

/// 从 Android-x86 ISO 中抽取 kernel / initrd，供 -kernel 直启。
///
/// 为什么不用 ISO 自带的 GRUB 引导：默认 Live 条目的内核参数走 virtio-gpu DRM 路径，
/// 在部分 QEMU 构建（如 MacPorts）上 gralloc-gbm 起不来 → SurfaceFlinger 崩溃循环 → 永远黑屏
/// （实机踩坑，crash 栈：GLExtensions::initWithEGLStrings strlen(NULL)）。
/// 直启允许我们传 nomodeset 走软件渲染 + SETUPWIZARD=0 跳过设置向导。
public enum ISOBootAssets {
    public struct Assets: Equatable {
        public let kernel: URL
        public let initrd: URL

        public init(kernel: URL, initrd: URL) {
            self.kernel = kernel
            self.initrd = initrd
        }
    }

    /// 内核命令行：SETUPWIZARD=0 跳过设置向导；SRC=/ 指向 ISO 根目录。
    /// nomodeset 仅软件渲染需要（VESA + SwiftShader 保命路径）；
    /// virgl 硬件加速必须走 virtio-gpu DRM，加 nomodeset 会把 3D 加速一并禁掉。
    public static func kernelCommandLine(softwareRendering: Bool) -> String {
        var parts = ["root=/dev/ram0", "androidboot.hardware=android_x86_64", "SRC=/"]
        if softwareRendering {
            parts.append("nomodeset")
        }
        parts.append("SETUPWIZARD=0")
        return parts.joined(separator: " ")
    }

    public static func assetsDirectory(for iso: URL, base: URL) -> URL {
        let key = iso.lastPathComponent
            .replacingOccurrences(of: " ", with: "_")
        return base.appendingPathComponent("boot-assets/\(key)", isDirectory: true)
    }

    /// 抽取 kernel 与 initrd.img（已存在则直接复用）。macOS 自带 tar 支持 ISO9660。
    public static func extract(from iso: URL, into directory: URL) throws -> Assets {
        let fm = FileManager.default
        let kernel = directory.appendingPathComponent("kernel")
        let initrd = directory.appendingPathComponent("initrd.img")

        if fm.fileExists(atPath: kernel.path), fm.fileExists(atPath: initrd.path) {
            return Assets(kernel: kernel, initrd: initrd)
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        p.arguments = ["-xf", iso.path, "-C", directory.path, "kernel", "initrd.img"]
        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = Pipe()
        try p.run()
        let data = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        guard p.terminationStatus == 0,
              fm.fileExists(atPath: kernel.path),
              fm.fileExists(atPath: initrd.path) else {
            let message = String(decoding: data, as: UTF8.self)
            throw BootAssetError.extractionFailed(message)
        }
        return Assets(kernel: kernel, initrd: initrd)
    }

    enum BootAssetError: LocalizedError {
        case extractionFailed(String)

        var errorDescription: String? {
            switch self {
            case .extractionFailed(let message):
                return "从 ISO 抽取引导文件失败：\(message)"
            }
        }
    }
}
