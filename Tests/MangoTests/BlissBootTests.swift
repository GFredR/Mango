import XCTest
@testable import Mango

final class BlissBootTests: XCTestCase {
    // MARK: - Bliss 内核命令行方言（实测配方钉死，防回归）

    func testBlissCommandLinePersistent() {
        let cmdline = ISOBootAssets.blissKernelCommandLine(softwareRendering: true,
                                                           src: "/android-2024-10-11")
        // 必须带 console=ttyS0：Bliss init 不认 androidboot.console（实测）
        XCTAssertTrue(cmdline.contains("console=ttyS0"))
        // 不准带 androidboot.hardware：initrd 内置 bliss_x86_64
        XCTAssertFalse(cmdline.contains("androidboot.hardware"))
        // 不准带 VIRT_WIFI=0：Bliss 无 eth0 改名问题
        XCTAssertFalse(cmdline.contains("VIRT_WIFI"))
        // 不准带 AUTO_INSTALL：模板盘没有安装阶段
        XCTAssertFalse(cmdline.contains("AUTO_INSTALL"))
        XCTAssertTrue(cmdline.contains("SRC=/android-2024-10-11"))
        XCTAssertTrue(cmdline.contains("nomodeset"))
        XCTAssertTrue(cmdline.contains("HWACCEL=0"))
        XCTAssertTrue(cmdline.contains("SETUPWIZARD=0"))
    }

    func testBlissCommandLineWithoutSrcIsAutoDetect() {
        // 无 src = initrd 自动探测（Live/安装模式）
        let cmdline = ISOBootAssets.blissKernelCommandLine(softwareRendering: true)
        XCTAssertFalse(cmdline.contains("SRC="))
        XCTAssertFalse(cmdline.contains("iso-scan"))
    }

    // MARK: - QEMUCommandBuilder .blissPersistent

    private func buildConfig(backend: DeviceConfig.GraphicsBackend = .swiftShader) -> DeviceConfig {
        DeviceConfig(cpuCores: 4, memoryGB: 4, graphicsBackend: backend)
    }

    func testBlissPersistentBuildsWithKernelAssets() throws {
        let kernel = URL(fileURLWithPath: "/tmp/fake-kernel")
        let initrd = URL(fileURLWithPath: "/tmp/fake-initrd")
        let assets = ISOBootAssets.Assets(kernel: kernel, initrd: initrd)
        let disk = URL(fileURLWithPath: "/tmp/template.qcow2")

        let args = QEMUCommandBuilder.buildArguments(
            config: buildConfig(),
            diskImage: disk,
            bootAssets: assets,
            adbHostPort: 15555,
            vncPort: 6002,
            bootTarget: .blissPersistent(srcPath: "/android-2024-10-11"),
            serialSocketPath: "/tmp/serial.sock")

        // 模板盘走 virtio-blk，且无 ISO（用户没有 ISO）
        XCTAssertTrue(args.contains { $0.contains("file=/tmp/template.qcow2") })
        XCTAssertFalse(args.contains { $0.contains("media=cdrom") })
        // 直启内核 + Bliss 方言
        let appendIdx = args.firstIndex(of: "-append")!
        let cmdline = args[appendIdx + 1]
        XCTAssertTrue(cmdline.contains("SRC=/android-2024-10-11"))
        XCTAssertTrue(cmdline.contains("console=ttyS0"))
        XCTAssertFalse(cmdline.contains("androidboot.hardware"))
        // 无 ISO 时不准退回 GRUB 引导
        XCTAssertFalse(args.contains("order=c"))
        // 串口 socket 必须在（坑：曾漏传导致安装驱动连空管道）
        XCTAssertTrue(args.contains("unix:/tmp/serial.sock,server,nowait"))
    }

    func testBlissPersistentWithoutAssetsHasNoKernelPath() {
        // bootAssets 缺失时不准静默挂 GRUB（GPT+BIOS 引导未验证）——参数里不能出现 kernel 引导
        let args = QEMUCommandBuilder.buildArguments(
            config: buildConfig(),
            diskImage: URL(fileURLWithPath: "/tmp/template.qcow2"),
            bootAssets: nil,
            bootTarget: .blissPersistent(srcPath: "/android-2024-10-11"))
        XCTAssertFalse(args.contains("-kernel"))
    }

    func testAndroidX86PersistentUnchanged() {
        // 旧路径（android-x86 ISO 流程）行为不得被 Bliss 改动波及
        let assets = ISOBootAssets.Assets(kernel: URL(fileURLWithPath: "/tmp/k"),
                                          initrd: URL(fileURLWithPath: "/tmp/i"))
        let args = QEMUCommandBuilder.buildArguments(
            config: buildConfig(),
            diskImage: URL(fileURLWithPath: "/tmp/disk.qcow2"),
            bootAssets: assets,
            bootTarget: .persistent(srcPath: "/android-9.0-r2"))
        let appendIdx = args.firstIndex(of: "-append")!
        let cmdline = args[appendIdx + 1]
        XCTAssertTrue(cmdline.contains("androidboot.hardware=android_x86_64"))
        XCTAssertTrue(cmdline.contains("VIRT_WIFI=0"))
        XCTAssertTrue(cmdline.contains("SRC=/android-9.0-r2"))
    }
}
