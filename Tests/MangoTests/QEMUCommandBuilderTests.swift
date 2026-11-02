import XCTest
@testable import Mango

final class QEMUCommandBuilderTests: XCTestCase {
    private let disk = URL(fileURLWithPath: "/tmp/android_x86.qcow2")

    func testAcceleratorIsHVF() {
        let args = QEMUCommandBuilder.buildArguments(config: .default, diskImage: disk)
        XCTAssertTrue(args.contains("hvf"), "必须使用 macOS HVF 硬件加速")
    }

    func testCPUAndMemoryFlags() {
        let config = DeviceConfig(cpuCores: 6, memoryGB: 8, graphicsBackend: .virgl)
        let args = QEMUCommandBuilder.buildArguments(config: config, diskImage: disk)
        XCTAssertTrue(args.contains("-smp"))
        XCTAssertTrue(args.contains("6"))
        XCTAssertTrue(args.contains("-m"))
        XCTAssertTrue(args.contains("8G"))
    }

    func testVirglBackendUsesEGLHeadless() {
        let args = QEMUCommandBuilder.buildArguments(config: .default, diskImage: disk)
        XCTAssertTrue(args.contains("virtio-vga-gl"))
        XCTAssertTrue(args.contains("egl-headless"), "virgl 必须配 egl-headless 才能在无窗口模式下有 GL")
    }

    func testSwiftShaderBackendFallback() {
        let config = DeviceConfig(cpuCores: 2, memoryGB: 2, graphicsBackend: .swiftShader)
        let args = QEMUCommandBuilder.buildArguments(config: config, diskImage: disk)
        XCTAssertTrue(args.contains("virtio-vga"))
        XCTAssertTrue(args.contains("none"), "软渲染走 -display none")
        XCTAssertFalse(args.contains("egl-headless"), "软渲染不得开启 GL 直通")
    }

    func testAdbPortForwarding() {
        let args = QEMUCommandBuilder.buildArguments(config: .default, diskImage: disk)
        // adb 端口必须只绑 localhost（防局域网任意主机 adb connect 进 VM）
        XCTAssertTrue(args.contains { $0.contains("hostfwd=tcp:127.0.0.1:5555-:5555") })
        XCTAssertFalse(args.contains { $0.contains("hostfwd=tcp::5555-:5555") })
    }

    func testAdbHostPortIsConfigurable() {
        // 孤儿 QEMU 可能占着 5555，端口必须可动态分配（实机踩坑）
        let args = QEMUCommandBuilder.buildArguments(config: .default,
                                                     diskImage: disk,
                                                     adbHostPort: 5560)
        XCTAssertTrue(args.contains { $0.contains("hostfwd=tcp:127.0.0.1:5560-:5555") })
    }

    func testOptionalISOIncludedOnlyWhenProvided() {
        let without = QEMUCommandBuilder.buildArguments(config: .default, diskImage: disk)
        XCTAssertFalse(without.contains { $0.contains("media=cdrom") })

        let iso = URL(fileURLWithPath: "/tmp/android-x86.iso")
        let with = QEMUCommandBuilder.buildArguments(config: .default,
                                                     diskImage: disk,
                                                     installISO: iso)
        XCTAssertTrue(with.contains { $0.contains("media=cdrom") })
        XCTAssertTrue(with.contains { $0.contains(iso.path) })
    }

    func testISOCDDeviceAttachesToIdeBusOnQ35() {
        // q35 无默认 SCSI 总线，scsi-cd 会导致 QEMU 直接退出（实机踩坑）
        let iso = URL(fileURLWithPath: "/tmp/android-x86.iso")
        let args = QEMUCommandBuilder.buildArguments(config: .default,
                                                     diskImage: disk,
                                                     installISO: iso)
        XCTAssertTrue(args.contains("ide-cd,drive=cd0"))
        XCTAssertFalse(args.contains { $0.contains("scsi") }, "q35 上不得再出现 SCSI 设备")
    }

    func testBootAssetsEnableDirectKernelBoot() {
        // 直启绕过 ISO GRUB 默认条目（virtio-gpu DRM 路径在部分 QEMU 上 SF 崩溃黑屏）
        let iso = URL(fileURLWithPath: "/tmp/android-x86.iso")
        let assets = ISOBootAssets.Assets(
            kernel: URL(fileURLWithPath: "/tmp/boot-assets/kernel"),
            initrd: URL(fileURLWithPath: "/tmp/boot-assets/initrd.img")
        )
        let args = QEMUCommandBuilder.buildArguments(config: .default,
                                                     diskImage: disk,
                                                     installISO: iso,
                                                     bootAssets: assets)
        XCTAssertTrue(args.contains("-kernel"))
        XCTAssertTrue(args.contains("/tmp/boot-assets/kernel"))
        XCTAssertTrue(args.contains("-initrd"))
        XCTAssertTrue(args.contains("/tmp/boot-assets/initrd.img"))
        guard let appendIndex = args.firstIndex(of: "-append") else {
            return XCTFail("直启必须带 -append")
        }
        let cmdline = args[args.index(after: appendIndex)]
        XCTAssertFalse(cmdline.contains("nomodeset"), "virgl 硬件加速必须走 DRM，不得禁用 KMS")
        XCTAssertTrue(cmdline.contains("SETUPWIZARD=0"), "跳过设置向导")
        XCTAssertTrue(cmdline.contains("SRC=/"))
        XCTAssertFalse(args.contains("order=d"), "直启时不再需要光驱引导")
    }

    func testSoftwareRenderingKeepsNomodeset() {
        // 软渲染兜底路径必须 nomodeset（virtio DRM 上 gralloc-gbm 起不来，实机踩坑）
        let iso = URL(fileURLWithPath: "/tmp/android-x86.iso")
        let assets = ISOBootAssets.Assets(
            kernel: URL(fileURLWithPath: "/tmp/boot-assets/kernel"),
            initrd: URL(fileURLWithPath: "/tmp/boot-assets/initrd.img")
        )
        let config = DeviceConfig(cpuCores: 4, memoryGB: 4, graphicsBackend: .swiftShader)
        let args = QEMUCommandBuilder.buildArguments(config: config,
                                                     diskImage: disk,
                                                     installISO: iso,
                                                     bootAssets: assets)
        guard let appendIndex = args.firstIndex(of: "-append") else {
            return XCTFail("直启必须带 -append")
        }
        XCTAssertTrue(args[args.index(after: appendIndex)].contains("nomodeset"))
    }

    func testFallbackToGrubBootWhenNoAssets() {
        let iso = URL(fileURLWithPath: "/tmp/android-x86.iso")
        let args = QEMUCommandBuilder.buildArguments(config: .default,
                                                     diskImage: disk,
                                                     installISO: iso,
                                                     bootAssets: nil)
        XCTAssertTrue(args.contains("order=d"), "无直启资产时回退光驱 GRUB 引导")
        XCTAssertFalse(args.contains("-kernel"))
    }

    func testUSBDevicesHaveExplicitXHCIController() {
        // MacPorts QEMU 11 的 q35 无默认 USB 总线，usb-kbd/usb-tablet 会启动失败（实机踩坑）
        let args = QEMUCommandBuilder.buildArguments(config: .default, diskImage: disk)
        XCTAssertTrue(args.contains("qemu-xhci,id=xhci"))
        let xhciIndex = args.firstIndex(of: "qemu-xhci,id=xhci")
        let kbdIndex = args.firstIndex(of: "usb-kbd")
        let tabletIndex = args.firstIndex(of: "usb-tablet")
        XCTAssertNotNil(xhciIndex)
        XCTAssertNotNil(kbdIndex)
        XCTAssertNotNil(tabletIndex)
        XCTAssertLessThan(xhciIndex!, kbdIndex!, "XHCI 控制器必须先于 USB 设备")
        XCTAssertLessThan(xhciIndex!, tabletIndex!, "XHCI 控制器必须先于 USB 设备")
    }

    func testMappingProfileCodableRoundTrip() throws {
        let profile = MappingProfile(
            name: "默认射击预设",
            bindings: [
                Binding(source: .keyCode(12), target: .tap(x: 0.5, y: 0.9)),
                Binding(source: .gamepadAxis(pad: "pad0", axis: "leftThumbstick"),
                        target: .tap(x: 0.2, y: 0.7)),
                Binding(source: .gamepadButton("A"),
                        target: .swipe(x1: 0.3, y1: 0.8, x2: 0.3, y2: 0.4, durationMs: 120))
            ],
            joystickBindings: [
                JoystickBinding(name: "移动摇杆",
                                cx: 0.15, cy: 0.8, radius: 0.12,
                                assignments: JoystickBinding.wasdPreset)
            ]
        )
        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(MappingProfile.self, from: data)
        XCTAssertEqual(decoded, profile)
    }
}

// MARK: - 持久化安装（2026-10-27：AUTO_INSTALL=force 全自动安装 + 磁盘持久化引导，全流程实机验证）

final class BootTargetTests: XCTestCase {
    private let disk = URL(fileURLWithPath: "/tmp/a.qcow2")
    private let iso = URL(fileURLWithPath: "/tmp/android-x86_64-9.0-r2.iso")
    private let assets = ISOBootAssets.Assets(
        kernel: URL(fileURLWithPath: "/tmp/boot-assets/kernel"),
        initrd: URL(fileURLWithPath: "/tmp/boot-assets/initrd.img"))

    func testAutoInstallCmdline() {
        let args = QEMUCommandBuilder.buildArguments(config: .default,
                                                     diskImage: disk,
                                                     installISO: iso,
                                                     bootAssets: assets,
                                                     bootTarget: .autoInstall)
        XCTAssertTrue(args.contains("-no-reboot"), "安装完成 Reboot 后 QEMU 必须退出")
        guard let i = args.firstIndex(of: "-append") else { return XCTFail("缺 -append") }
        let cmdline = args[args.index(after: i)]
        XCTAssertTrue(cmdline.contains("AUTO_INSTALL=force"), "全自动安装参数")
        XCTAssertTrue(cmdline.contains("SRC=/"), "安装源是 ISO 根")
        XCTAssertTrue(cmdline.contains("console=ttyS0"), "串口控制台供驱动选 Reboot")
        XCTAssertTrue(args.contains { $0.contains("id=hd0") }, "安装目标盘必须挂载")
        XCTAssertTrue(args.contains { $0.contains("media=cdrom") }, "安装源 ISO 必须挂载")
    }

    func testPersistentCmdline() {
        // 运行时 effectiveBackend 会把 virgl 回退成 swiftShader（无 egl-headless 的 QEMU）
        let config = DeviceConfig(cpuCores: 4, memoryGB: 4, graphicsBackend: .swiftShader)
        let args = QEMUCommandBuilder.buildArguments(config: config,
                                                     diskImage: disk,
                                                     installISO: nil,
                                                     bootAssets: assets,
                                                     bootTarget: .persistent(srcPath: "/android-9.0-r2"))
        XCTAssertFalse(args.contains { $0.contains("media=cdrom") }, "持久化引导不需要 ISO")
        guard let i = args.firstIndex(of: "-append") else { return XCTFail("缺 -append") }
        let cmdline = args[args.index(after: i)]
        XCTAssertTrue(cmdline.contains("SRC=/android-9.0-r2"), "从分区内的系统目录引导")
        XCTAssertTrue(cmdline.contains("nomodeset"), "当前 MacPorts QEMU 无 virgl，保持软渲染路径")
        XCTAssertFalse(cmdline.contains("AUTO_INSTALL"), "不得再触发安装")
        // ⚠️ 常规引导必须把 guest shell 挂到串口——漏传时串口命令全部发进空管道（实机踩坑）
        XCTAssertTrue(cmdline.contains("androidboot.console=ttyS0"), "guest shell 必须在串口上")
    }

    func testInstalledSrcPathParsing() {
        XCTAssertEqual(ISOBootAssets.installedSrcPath(
            for: URL(fileURLWithPath: "/x/android-x86_64-9.0-r2.iso")), "android-9.0-r2")
        XCTAssertEqual(ISOBootAssets.installedSrcPath(
            for: URL(fileURLWithPath: "weird-name.iso")), "android-9.0-r2", "解析失败回退默认")
        XCTAssertEqual(ISOBootAssets.installedSrcPath(for: nil), "android-9.0-r2")
    }
}

// MARK: - 串口命令通道 + 竖屏 + 输入法（2026-10-27 实机验证：wm size 竖排 / Trime 端到端安装）

final class GuestConsoleTests: XCTestCase {
    func testSerialSocketForwardedToQemu() {
        let args = QEMUCommandBuilder.buildArguments(config: .default,
                                                     diskImage: URL(fileURLWithPath: "/tmp/a.qcow2"),
                                                     serialSocketPath: "/tmp/console.sock")
        guard let i = args.firstIndex(of: "-serial") else { return XCTFail("必须传 -serial（曾经漏传导致安装驱动连空）") }
        XCTAssertEqual(args[args.index(after: i)], "unix:/tmp/console.sock,server,nowait")
    }

    func testMarkerRegexMatchesOnlyExpandedForm() {
        let regex = try! NSRegularExpression(pattern: "__mangodone[0-9]+__([0-9]+)__")
        // 输出行是 __mangodone7__0__；回显行含字面 $__ 不得命中
        let output = "wm size reset\n__mangodone7__0__\n"
        XCTAssertEqual(regex.numberOfMatches(in: output, range: NSRange(output.startIndex..., in: output)), 1)
        let echo = "echo __mangodone7__$?__\n"
        XCTAssertEqual(regex.numberOfMatches(in: echo, range: NSRange(echo.startIndex..., in: echo)), 0)
        // 完成码解析用前缀剥离（勿用 split("_")：切出空串会静默挂死——实机踩坑）
        let match = "__mangodone7__0__"
        let prefix = GuestConsole.markerPrefix(for: 7)
        XCTAssertTrue(match.hasPrefix(prefix), "标记必须全小写：串口 tty 的 iuclc 会把输入转小写")
        XCTAssertEqual(Int(match.dropFirst(prefix.count).dropLast(2)), 0)
    }

    func testExtractTrimeId() {
        let sample = """
          mId=com.android.inputmethod.latin/.LatinIME mSettingsActivityName=x
        """
        XCTAssertNil(GuestConsole.extractTrimeId(from: sample))
        let withTrime = """
            mId=com.osfans.trime/.ime.core.TrimeInputMethodService mSettingsActivityName=com.osfans.trime.ui.main.MainActivity mIsVrOnly=false
        """
        XCTAssertEqual(GuestConsole.extractTrimeId(from: withTrime),
                       "com.osfans.trime/.ime.core.TrimeInputMethodService")
    }

    func testLooksLikeApkRejectsGarbage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("fake.apk")
        try Data("not an apk".utf8).write(to: fake)
        XCTAssertFalse(VMProcessManager.looksLikeApk(at: fake))
        try (Data([0x50, 0x4B, 0x03, 0x04]) + Data(repeating: 0, count: 1_000_001)).write(to: fake)
        XCTAssertTrue(VMProcessManager.looksLikeApk(at: fake))
    }
}
