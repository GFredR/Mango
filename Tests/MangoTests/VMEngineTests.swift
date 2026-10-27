import XCTest
@testable import Mango

final class VMEngineTests: XCTestCase {

    // MARK: - QemuLocator

    func testQemuLocatorFindsFixedCandidate() {
        let found = QemuLocator.locate(
            fileExists: { $0 == "/opt/homebrew/bin/qemu-system-x86_64" },
            pathEnv: nil
        )
        XCTAssertEqual(found, "/opt/homebrew/bin/qemu-system-x86_64")
    }

    func testQemuLocatorFallsBackToPATH() {
        let found = QemuLocator.locate(
            fileExists: { $0 == "/some/custom/qemu-system-x86_64" },
            pathEnv: "/usr/bin:/some/custom"
        )
        XCTAssertEqual(found, "/some/custom/qemu-system-x86_64")
    }

    func testQemuLocatorReturnsNilWhenMissing() {
        XCTAssertNil(QemuLocator.locate(fileExists: { _ in false }, pathEnv: "/usr/bin"))
    }

    // MARK: - ImageValidation

    func testImageExtensionSupport() {
        XCTAssertTrue(ImageValidation.isSupported("android-x86_64-9.0-r3.iso"))
        XCTAssertTrue(ImageValidation.isSupported("BlissOS.img"))
        XCTAssertFalse(ImageValidation.isSupported("notes.txt"))
        XCTAssertFalse(ImageValidation.isSupported("noext"))
    }

    func testImageSizePlausible() {
        XCTAssertTrue(ImageValidation.isPlausibleImage(sizeBytes: 900_000_000))
        XCTAssertFalse(ImageValidation.isPlausibleImage(sizeBytes: 500))
    }

    func testUniqueDestinationName() {
        let existing: Set<String> = ["a.iso"]
        XCTAssertEqual(ImageValidation.uniqueDestinationName("b.iso", existing: existing), "b.iso")
        XCTAssertEqual(ImageValidation.uniqueDestinationName("a.iso", existing: existing), "(1) a.iso")
        XCTAssertEqual(
            ImageValidation.uniqueDestinationName("a.iso", existing: ["a.iso", "(1) a.iso"]),
            "(2) a.iso"
        )
    }

    // MARK: - QEMUCommandBuilder 补充

    func testBuilderOmitsDiskEntriesWhenDiskImageNil() {
        let args = QEMUCommandBuilder.buildArguments(config: .default, diskImage: nil)
        XCTAssertFalse(args.contains { $0.contains("hd0") })
    }

    func testBuilderSetsBootOrderForISO() {
        let iso = URL(fileURLWithPath: "/tmp/android-x86.iso")
        let args = QEMUCommandBuilder.buildArguments(config: .default,
                                                     diskImage: nil,
                                                     installISO: iso)
        XCTAssertTrue(args.contains { $0 == "order=d" }, "ISO 引导时必须设置光驱优先启动")
    }

    func testBuilderNoBootOrderWithoutISO() {
        let args = QEMUCommandBuilder.buildArguments(config: .default, diskImage: nil)
        XCTAssertFalse(args.contains { $0 == "order=d" })
    }
}

final class VNCArgsTests: XCTestCase {
    func testVNCAlwaysEnabledOnLoopback() {
        let args = QEMUCommandBuilder.buildArguments(config: .default, diskImage: nil)
        XCTAssertTrue(args.contains("127.0.0.1:1"), "画面必须经 VNC 内嵌")
        XCTAssertFalse(args.contains("cocoa"), "不得再开 QEMU 独立窗口")
    }

    func testVNCPortMatchesDisplayNumber() {
        let args = QEMUCommandBuilder.buildArguments(config: .default,
                                                     diskImage: URL(fileURLWithPath: "/tmp/a.qcow2"),
                                                     vncPort: 5903)
        XCTAssertTrue(args.contains("127.0.0.1:3"), "VNC 显示号必须随端口推导")
    }
}

final class BackendFallbackTests: XCTestCase {
    func testVirglKeptWhenEGLHeadlessAvailable() {
        let output = "none\ncocoa\negl-headless\ndbus"
        let backend = VMProcessManager.effectiveBackend(configured: .virgl, displayHelp: output)
        XCTAssertEqual(backend, .virgl)
    }

    func testVirglFallsBackWithoutEGLHeadless() {
        let output = "none\ncocoa"
        let backend = VMProcessManager.effectiveBackend(configured: .virgl, displayHelp: output)
        XCTAssertEqual(backend, .swiftShader)
    }

    func testSwiftShaderPassesThroughRegardless() {
        let backend = VMProcessManager.effectiveBackend(configured: .swiftShader, displayHelp: "")
        XCTAssertEqual(backend, .swiftShader)
    }
}
