import Foundation

/// 从 Android-x86 ISO 中抽取 kernel / initrd，供 -kernel 直启。
///
/// Bliss OS（android-x86 直系 fork）的内核命令行方言差异实测确认（见 blissKernelCommandLine）。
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

    /// 内核命令行。SETUPWIZARD=0 跳过设置向导；SRC 指向系统目录
    ///（Live 引导 = ISO 根；持久化引导 = 装好的分区路径，如 /android-9.0-r2）。
    /// nomodeset 仅软件渲染需要（VESA + SwiftShader 保命路径）；
    /// virgl 硬件加速必须走 virtio-gpu DRM，加 nomodeset 会把 3D 加速一并禁掉。
    /// autoInstall：AUTO_INSTALL=force 走 Android-x86 安装器的全自动路径（零交互），
    ///   且必须带串口控制台（App 经串口在安装完成的对话框里选择 Reboot 退场）。
    /// guestShellOnSerial：把 guest 的 console shell 挂到 ttyS0（App 的命令通道依赖它）。
    ///   ⚠️ 持久化/常规引导必须传 true——曾经漏传，Android 的 console 服务把 shell 挂在
    ///   VGA 上，串口命令全部发进空管道，竖屏/输入法等功能静默失效（实机踩坑）。
    ///   只加 androidboot.console 不加 console= ：内核启动信息仍显示在 VGA 上。
    public static func kernelCommandLine(softwareRendering: Bool,
                                         src: String = "/",
                                         autoInstall: Bool = false,
                                         serialConsole: Bool = false,
                                         guestShellOnSerial: Bool = false) -> String {
        var parts = ["root=/dev/ram0", "androidboot.hardware=android_x86_64", "SRC=\(src)"]
        if serialConsole {
            parts += ["console=ttyS0", "androidboot.console=ttyS0"]
        } else if guestShellOnSerial {
            parts.append("androidboot.console=ttyS0")
        }
        if autoInstall {
            parts.append("AUTO_INSTALL=force")
        }
        if softwareRendering {
            parts.append("nomodeset")
        }
        parts.append("SETUPWIZARD=0")
        // ⚠️ Android-x86 的 init.sh 默认把 eth0 改名 wifi_eth 再建 virt_wifi 交给 WiFi 框架，
        // 但 WiFi 路径 DHCP 从未跑通；而 AOSP 以太网框架只跟踪 eth\d 命名的接口。
        // VIRT_WIFI=0 跳过改名 → eth0 被原生以太网框架接管 → DHCP/网络全通（实机验证）。
        parts.append("VIRT_WIFI=0")
        return parts.joined(separator: " ")
    }

    /// Bliss OS（android-x86 直系 fork）的内核命令行，方言差异实测确认：
    /// - **不传 SRC 之外的一切探测类参数**：live/安装引导靠 initrd 自动探测（传 iso-scan 会卡扫描循环）
    /// - **必须 console=ttyS0**（带 console=）：Bliss 的 init 不认 androidboot.console=ttyS0，
    ///   串口才既看得到内核日志，安装驱动也依赖串口
    /// - **不传 androidboot.hardware**：initrd 内置（bliss_x86_64）
    /// - **不传 VIRT_WIFI=0**：Bliss 不做 eth0→wifi_eth 改名，网络零改造直接通
    /// - 持久化引导：SRC 指向模板盘内的系统目录（/android-2024-10-11）
    public static func blissKernelCommandLine(softwareRendering: Bool,
                                              src: String? = nil) -> String {
        var parts = ["root=/dev/ram0", "console=ttyS0"]
        if let src { parts.append("SRC=\(src)") }
        if softwareRendering {
            parts += ["nomodeset", "HWACCEL=0"]
        }
        parts.append("SETUPWIZARD=0")
        return parts.joined(separator: " ")
    }

    /// 从 ISO 文件名推导安装后的系统目录名：
    /// android-x86_64-9.0-r2.iso → android-9.0-r2（安装脚本 asrc = android-$VER）
    public static func installedSrcPath(for iso: URL?) -> String {
        guard let name = iso?.lastPathComponent else { return "android-9.0-r2" }
        // android-x86_64-9.0-r2.iso → 9.0-r2
        guard let range = name.range(of: #"(\d+\.\d+-r\d+)"#, options: .regularExpression) else {
            return "android-9.0-r2"
        }
        return "android-\(name[range])"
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
