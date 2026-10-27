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
