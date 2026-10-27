import Foundation

/// 纯函数：把 DeviceConfig 与镜像路径拼装成 QEMU 启动参数。
/// 无任何副作用，可单测；由 VMProcessManager 调用。
///
/// 引导策略：
/// - 传 installISO（未安装阶段）：从 ISO 引导（Android-x86 支持 Live 模式，免装先跑）
/// - 传 diskImage：从 qcow2 系统盘引导
public enum QEMUCommandBuilder {
    /// -vnc 127.0.0.1:1 对应的宿主端口
    public static let vncPort: UInt16 = 5901

    public static func buildArguments(config: DeviceConfig,
                                      diskImage: URL?,
                                      installISO: URL? = nil,
                                      bootAssets: ISOBootAssets.Assets? = nil,
                                      adbHostPort: UInt16 = 5555,
                                      vncPort: UInt16 = 5901) -> [String] {
        var args: [String] = []

        // macOS Hypervisor.framework 硬件加速；-name mango 是孤儿清理的识别标记
        args += ["-accel", "hvf"]
        args += ["-name", "mango"]
        args += ["-machine", "q35"]
        args += ["-cpu", "host"]

        args += ["-smp", String(max(1, config.cpuCores))]
        args += ["-m", "\(max(1, config.memoryGB))G"]

        // 系统盘（virtio-blk 减少 I/O 抖动）
        if let disk = diskImage {
            args += ["-drive", "if=none,id=hd0,format=qcow2,file=\(disk.path)"]
            args += ["-device", "virtio-blk-pci,drive=hd0"]
        }

        // Android-x86 安装/Live ISO：光驱仍然挂载（guest 经 SRC=/ 读取 system.sfs）
        if let iso = installISO {
            args += ["-drive", "if=none,id=cd0,format=raw,media=cdrom,file=\(iso.path)"]
            args += ["-device", "ide-cd,drive=cd0"]
        }

        // 直启内核（跳过 ISO GRUB；命令行按后端决定，见 ISOBootAssets 注释）
        if let assets = bootAssets {
            args += ["-kernel", assets.kernel.path]
            args += ["-initrd", assets.initrd.path]
            args += ["-append", ISOBootAssets.kernelCommandLine(
                softwareRendering: config.graphicsBackend == .swiftShader)]
        } else if installISO != nil {
            // 抽取失败时的兜底：仍从光驱 GRUB 引导（旧路径，仅 Live 控制台可用）
            args += ["-boot", "order=d"]
        }

        // 图形：virgl 硬件加速优先（egl-headless 提供 GL 渲染），软渲染兜底；
        // 画面统一经 VNC 内嵌到应用画布（-vnc 的显示号 = 端口 - 5900）
        args += ["-device", config.graphicsBackend.qemuDevice]
        args += ["-display", config.graphicsBackend == .virgl ? "egl-headless" : "none"]
        args += ["-vnc", "127.0.0.1:\(vncPort - 5900)"]

        // 网络 + adb 端口转发（宿主动态分配端口 → Guest 5555）
        args += ["-netdev", "user,id=net0,hostfwd=tcp::\(adbHostPort)-:5555"]
        args += ["-device", "virtio-net-pci,netdev=net0"]

        // 输入设备（部分 QEMU 构建 q35 无默认 USB 总线，必须显式给 XHCI 控制器）
        args += ["-device", "qemu-xhci,id=xhci"]
        args += ["-device", "usb-kbd"]
        args += ["-device", "usb-tablet"]

        return args
    }
}
