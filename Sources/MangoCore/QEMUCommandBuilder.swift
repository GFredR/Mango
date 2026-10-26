import Foundation

/// 纯函数：把 DeviceConfig 与镜像路径拼装成 QEMU 启动参数。
/// 无任何副作用，可单测；M2 由 VM 进程管理器调用。
public enum QEMUCommandBuilder {
    public static func buildArguments(config: DeviceConfig,
                                      diskImage: URL,
                                      installISO: URL? = nil) -> [String] {
        var args: [String] = []

        // macOS Hypervisor.framework 硬件加速
        args += ["-accel", "hvf"]
        args += ["-machine", "q35"]
        args += ["-cpu", "host"]

        args += ["-smp", String(max(1, config.cpuCores))]
        args += ["-m", "\(max(1, config.memoryGB))G"]

        // 磁盘（virtio-blk 减少 I/O 抖动）
        args += ["-drive", "if=none,id=hd0,format=qcow2,file=\(diskImage.path)"]
        args += ["-device", "virtio-blk-pci,drive=hd0"]

        // 首次安装时挂载 Android-x86 ISO（可选）
        if let iso = installISO {
            args += ["-drive", "if=none,id=cd0,format=raw,media=cdrom,file=\(iso.path)"]
            args += ["-device", "scsi-cd,drive=cd0"]
        }

        // 图形：virgl 硬件加速优先，软渲染兜底
        args += ["-device", config.graphicsBackend.qemuDevice]
        args += ["-display", config.graphicsBackend == .virgl ? "cocoa,gl=on" : "cocoa"]

        // 网络 + adb 端口转发（宿主 5555 → Guest 5555）
        args += ["-netdev", "user,id=net0,hostfwd=tcp::5555-:5555"]
        args += ["-device", "virtio-net-pci,netdev=net0"]

        // 输入设备
        args += ["-device", "usb-kbd"]
        args += ["-device", "usb-tablet"]

        return args
    }
}
