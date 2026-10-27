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
        XCTAssertTrue(args.contains { $0.contains("hostfwd=tcp::5555-:5555") })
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
        XCTAssertTrue(args.contains("order=d"), "ISO 引导必须先从光驱启动")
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
                        target: .joystick(cx: 0.2, cy: 0.7, radius: 0.1)),
                Binding(source: .gamepadButton("A"),
                        target: .swipe(x1: 0.3, y1: 0.8, x2: 0.3, y2: 0.4, durationMs: 120))
            ]
        )
        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(MappingProfile.self, from: data)
        XCTAssertEqual(decoded, profile)
    }
}
