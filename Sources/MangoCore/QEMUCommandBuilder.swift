import Foundation

/// 纯函数：把 DeviceConfig 与镜像路径拼装成 QEMU 启动参数。
/// 无任何副作用，可单测；由 VMProcessManager 调用。
///
/// 引导策略：
/// - 传 installISO（未安装阶段）：从 ISO 引导（Android-x86 支持 Live 模式，免装先跑）
/// - 传 diskImage：从 qcow2 系统盘引导
public enum QEMUCommandBuilder {
    /// 引导目标：
    /// - liveISO：Live 模式从 ISO 引导（未安装盘时的旧路径）
    /// - autoInstall：首次启动把 Android-x86 全自动安装到磁盘（AUTO_INSTALL=force 零交互）
    /// - persistent(srcPath)：从装好的磁盘引导（SRC 指向分区内的系统目录），数据持久化
    /// - blissPersistent(srcPath)：Bliss 13 模板盘持久化引导——无 ISO、无安装阶段，
    ///   模板盘预装系统，参数走 Bliss 方言（见 ISOBootAssets.blissKernelCommandLine）
    public enum BootTarget: Equatable {
        case liveISO
        case autoInstall
        case persistent(srcPath: String)
        case blissPersistent(srcPath: String)
    }

    public static func buildArguments(config: DeviceConfig,
                                      diskImage: URL?,
                                      installISO: URL? = nil,
                                      bootAssets: ISOBootAssets.Assets? = nil,
                                      adbHostPort: UInt16 = 5555,
                                      vncPort: UInt16 = 5901,
                                      bootTarget: BootTarget = .liveISO,
                                      serialSocketPath: String? = nil,
                                      qmpSocketPath: String? = nil) -> [String] {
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
        switch bootTarget {
        case .autoInstall:
            if let assets = bootAssets {
                args += ["-kernel", assets.kernel.path]
                args += ["-initrd", assets.initrd.path]
                args += ["-append", ISOBootAssets.kernelCommandLine(
                    softwareRendering: config.graphicsBackend == .swiftShader,
                    src: "/",
                    autoInstall: true,
                    serialConsole: true)]
            } else if installISO != nil {
                args += ["-boot", "order=d"]
            }
            // 安装完成的对话框选 Reboot 后，guest 重启即退出 QEMU（不再循环重装）
            args += ["-no-reboot"]
        case .persistent(let srcPath):
            if let assets = bootAssets {
                args += ["-kernel", assets.kernel.path]
                args += ["-initrd", assets.initrd.path]
                args += ["-append", ISOBootAssets.kernelCommandLine(
                    softwareRendering: config.graphicsBackend == .swiftShader,
                    src: srcPath,
                    guestShellOnSerial: true)]
            } else {
                // 无内核资产时从磁盘自身的 GRUB 引导（安装时装了 GRUB）
                args += ["-boot", "order=c"]
            }
        case .blissPersistent(let srcPath):
            // Bliss 模板盘：kernel/initrd 随模板档案分发（用户没有 ISO 可抽取），
            // 所以这里 bootAssets 是硬前提，缺失交给调用方校验而非静默回退 GRUB
            // （GPT 盘 + BIOS GRUB 引导未验证，不可靠）。
            if let assets = bootAssets {
                args += ["-kernel", assets.kernel.path]
                args += ["-initrd", assets.initrd.path]
                args += ["-append", ISOBootAssets.blissKernelCommandLine(
                    softwareRendering: config.graphicsBackend == .swiftShader,
                    src: srcPath)]
            }
        case .liveISO:
            if let assets = bootAssets {
                args += ["-kernel", assets.kernel.path]
                args += ["-initrd", assets.initrd.path]
                args += ["-append", ISOBootAssets.kernelCommandLine(
                    softwareRendering: config.graphicsBackend == .swiftShader,
                    guestShellOnSerial: true)]
            } else if installISO != nil {
                args += ["-boot", "order=d"]
            }
        }

        // 图形：virgl 硬件加速优先（egl-headless 提供 GL 渲染），软渲染兜底；
        // 画面统一经 VNC 内嵌到应用画布（-vnc 的显示号 = 端口 - 5900）
        args += ["-device", config.graphicsBackend.qemuDevice]
        args += ["-display", config.graphicsBackend == .virgl ? "egl-headless" : "none"]
        args += ["-vnc", "127.0.0.1:\(vncPort - 5900)"]

        // 网络 + adb 端口转发（宿主动态分配端口 → Guest 5555）
        // ⚠️ host 显式绑 127.0.0.1：空 host 会被 QEMU 解析为 0.0.0.0（对局域网开放），
        // 局域网内任意主机可尝试 `adb connect` 进 Android VM。仅本机 adb 需要，故锁 localhost。
        args += ["-netdev", "user,id=net0,hostfwd=tcp:127.0.0.1:\(adbHostPort)-:5555"]
        args += ["-device", "virtio-net-pci,netdev=net0"]

        // 输入设备（部分 QEMU 构建 q35 无默认 USB 总线，必须显式给 XHCI 控制器）
        // Bliss 模板路径：usb-tablet 会被 Android 当光标设备画假鼠标 + 竖屏不走信箱变换
        //（实测），换 virtio-input-multi-touch（真触摸屏，光标消失），指针经 QMP 注入。
        let isBliss: Bool = {
            if case .blissPersistent = bootTarget { return true }
            return false
        }()
        args += ["-device", "qemu-xhci,id=xhci"]
        args += ["-device", "usb-kbd"]
        if isBliss {
            // ⚠️ 设备名按本机 QEMU 实测：-device help 显示 virtio-multitouch-pci
            //（MacPorts 11.1.2 无 upstream 的 virtio-input-multi-touch-pci 命名，实机踩坑）
            args += ["-device", "virtio-multitouch-pci"]
            if let qmp = qmpSocketPath {
                args += ["-qmp", "unix:\(qmp),server,nowait"]
            }
        } else {
            args += ["-device", "usb-tablet"]
        }

        // 串口控制台（宿主 AF_UNIX）：安装驱动 / guest 命令通道都从这里走。
        // ⚠️ 曾经漏传 -serial：安装驱动连的是无人监听的 socket（安装全靠 AUTO_INSTALL 兜底）
        if let serial = serialSocketPath {
            args += ["-serial", "unix:\(serial),server,nowait"]
        }

        return args
    }
}
