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

// MARK: - 孤儿清理（2026-10-27：孤儿占端口导致启动失败/画面劫持）

final class OrphanCleanerTests: XCTestCase {
    func testParseMangoPIDsFromPsOutput() {
        let sample = """
        1234 /opt/local/bin/qemu-system-x86_64 -accel hvf -name mango -machine q35
         5678 /usr/bin/other-vm --run
        9999 /opt/local/bin/qemu-system-x86_64 -accel hvf（别的虚拟机，无标记）
        """
        let pids = OrphanCleaner.parseMangoPIDs(from: sample)
        XCTAssertEqual(pids, [1234], "只匹配带 -name mango 标记的 qemu")
    }

    func testParseExcludesGivenPIDs() {
        let sample = "1234 /opt/local/bin/qemu-system-x86_64 -name mango"
        let pids = OrphanCleaner.parseMangoPIDs(from: sample, excluding: [1234])
        XCTAssertTrue(pids.isEmpty)
    }

    func testParseIgnoresMalformedLines() {
        XCTAssertTrue(OrphanCleaner.parseMangoPIDs(from: "not-a-pid qemu").isEmpty)
        XCTAssertTrue(OrphanCleaner.parseMangoPIDs(from: "").isEmpty)
    }

    func testCommandLineCarriesOrphanMarker() {
        let args = QEMUCommandBuilder.buildArguments(
            config: .default,
            diskImage: URL(fileURLWithPath: "/tmp/a.qcow2"))
        guard let nameIndex = args.firstIndex(of: "-name") else {
            return XCTFail("必须带 -name 标记供孤儿清理识别")
        }
        XCTAssertEqual(args[args.index(after: nameIndex)], "mango")
    }
}
