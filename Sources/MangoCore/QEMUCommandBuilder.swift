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
                                      installISO: URL? = nil) -> [String] {
        var args: [String] = []

        // macOS Hypervisor.framework 硬件加速
        args += ["-accel", "hvf"]
        args += ["-machine", "q35"]
        args += ["-cpu", "host"]

        args += ["-smp", String(max(1, config.cpuCores))]
        args += ["-m", "\(max(1, config.memoryGB))G"]

        // 系统盘（virtio-blk 减少 I/O 抖动）
        if let disk = diskImage {
            args += ["-drive", "if=none,id=hd0,format=qcow2,file=\(disk.path)"]
            args += ["-device", "virtio-blk-pci,drive=hd0"]
        }

        // Android-x86 安装/Live ISO（可选；存在时优先从光驱引导）
        // q35 自带 ICH9 AHCI(SATA) 控制器，光驱挂 ide 总线；
        // scsi-cd 在 q35 上没有默认 SCSI 总线，会直接启动失败（实机踩过）
        if let iso = installISO {
            args += ["-drive", "if=none,id=cd0,format=raw,media=cdrom,file=\(iso.path)"]
            args += ["-device", "ide-cd,drive=cd0"]
            args += ["-boot", "order=d"]
        }

        // 图形：virgl 硬件加速优先（egl-headless 提供 GL 渲染），软渲染兜底；
        // 画面统一经 VNC（127.0.0.1:1，端口 5901）内嵌到应用画布
        args += ["-device", config.graphicsBackend.qemuDevice]
        args += ["-display", config.graphicsBackend == .virgl ? "egl-headless" : "none"]
        args += ["-vnc", "127.0.0.1:1"]

        // 网络 + adb 端口转发（宿主 5555 → Guest 5555）
        args += ["-netdev", "user,id=net0,hostfwd=tcp::5555-:5555"]
        args += ["-device", "virtio-net-pci,netdev=net0"]

        // 输入设备（部分 QEMU 构建 q35 无默认 USB 总线，必须显式给 XHCI 控制器）
        args += ["-device", "qemu-xhci,id=xhci"]
        args += ["-device", "usb-kbd"]
        args += ["-device", "usb-tablet"]

        return args
    }
}
