import XCTest
@testable import Mango

final class GuestSmokeTests: XCTestCase {
    // MARK: - 假 runner

    /// 静态字典 runner：命令 → 输出；缺失键 = 命令失败（nil）
    private func fake(_ responses: [String: String]) -> (String) -> String? {
        { responses[$0] }
    }

    private let downloadCmd = "ls /sdcard/Download/"
    private let privateCmd = "ls -d /sdcard/Android/data/*/files/Download 2>/dev/null"
    private let dfCmd = "df -h /sdcard"
    private let wmCmd = "wm size"
    private let dumpCmd = "dumpsys window"
    private let pkgsCmd = "pm list packages -3"
    private let plGet = "settings get secure pointer_location"
    private let plPut = "settings put secure pointer_location 0"

    private func healthyResponses(plValue: String = "0") -> [String: String] {
        [
            "getprop sys.boot_completed": "1",
            plGet: plValue,
            downloadCmd: "game.apk\nnotes.txt",
            privateCmd: "",
            dfCmd: "Filesystem Size Used Avail Use% Mounted on\n/dev/fuse 20G 8G 12G 40% /storage/emulated",
            wmCmd: "Physical size: 1024x768",
            dumpCmd: "  mCurrentFocus=Window{abc u0 com.example.game/com.example.MainActivity}",
            pkgsCmd: "package:com.a\npackage:com.b",
        ]
    }

    // MARK: - 用例

    func testHealthyGuestAllPass() {
        let checks = GuestSmoke.runChecks(runner: fake(healthyResponses()))
        XCTAssertEqual(checks.count, GuestSmoke.checkCount)
        XCTAssertEqual(checks.filter { $0.level == .fail }.count, 0)
        XCTAssertEqual(checks.filter { $0.level == .pass }.count, GuestSmoke.checkCount)
    }

    func testBootFailure() {
        var r = healthyResponses()
        r["getprop sys.boot_completed"] = "0"
        let checks = GuestSmoke.runChecks(runner: fake(r))
        let boot = checks.first { $0.name == "引导状态" }
        XCTAssertEqual(boot?.level, .fail)
    }

    func testBootCommandFails() {
        var r = healthyResponses()
        r["getprop sys.boot_completed"] = nil // 命令失败
        let checks = GuestSmoke.runChecks(runner: fake(r))
        XCTAssertEqual(checks.first { $0.name == "引导状态" }?.level, .fail)
    }

    func testPointerLocationFixesItself() {
        // 首次读到 1 → 主动关 → 复读为 0 = pass（附自动关闭说明）
        var gets = 0
        var r = healthyResponses()
        let runner: (String) -> String? = { cmd in
            if cmd == "settings get secure pointer_location" {
                gets += 1
                return gets == 1 ? "1" : "0"
            }
            return r[cmd]
        }
        let checks = GuestSmoke.runChecks(runner: runner)
        let pl = checks.first { $0.name == "指针位置浮层" }
        XCTAssertEqual(pl?.level, .pass)
    }

    func testPointerLocationStaysOn() {
        // 关闭命令执行后复读仍是 1 = fail
        var r = healthyResponses()
        r[plGet] = "1"
        r[plPut] = ""
        let checks = GuestSmoke.runChecks(runner: fake(r))
        XCTAssertEqual(checks.first { $0.name == "指针位置浮层" }?.level, .fail)
    }

    func testDownloadEmptyIsWarn() {
        var r = healthyResponses()
        r[downloadCmd] = ""
        let checks = GuestSmoke.runChecks(runner: fake(r))
        let dl = checks.first { $0.name == "Download 目录" }
        XCTAssertEqual(dl?.level, .warn)
    }

    func testDownloadMissingIsFail() {
        var r = healthyResponses()
        r[downloadCmd] = nil
        let checks = GuestSmoke.runChecks(runner: fake(r))
        XCTAssertEqual(checks.first { $0.name == "Download 目录" }?.level, .fail)
    }

    func testPrivateDownloadDirsWarn() {
        var r = healthyResponses()
        r[privateCmd] = "/sdcard/Android/data/com.browser/files/Download\n/sdcard/Android/data/com.other/files/Download"
        let checks = GuestSmoke.runChecks(runner: fake(r))
        let priv = checks.first { $0.name == "应用私有下载目录" }
        XCTAssertEqual(priv?.level, .warn)
        XCTAssertTrue(priv?.detail.contains("2 个应用") ?? false)
    }

    func testDfParsesAvailColumn() {
        let checks = GuestSmoke.runChecks(runner: fake(healthyResponses()))
        let df = checks.first { $0.name == "sdcard 空间" }
        XCTAssertEqual(df?.level, .pass)
        XCTAssertTrue(df?.detail.contains("12G") ?? false)
    }

    func testForegroundMissingIsWarn() {
        var r = healthyResponses()
        r[dumpCmd] = "  mFocusedApp=null" // 无 mCurrentFocus
        let checks = GuestSmoke.runChecks(runner: fake(r))
        XCTAssertEqual(checks.first { $0.name == "前台应用" }?.level, .warn)
    }

    func testPackagesEmptyIsWarn() {
        var r = healthyResponses()
        r[pkgsCmd] = ""
        let checks = GuestSmoke.runChecks(runner: fake(r))
        XCTAssertEqual(checks.first { $0.name == "第三方应用" }?.level, .warn)
    }

    func testAllCommandsFailStillReturnsCheckCount() {
        // 全命令失败：不该崩，各检查项给出 fail/warn 并保持数量锚点
        let checks = GuestSmoke.runChecks(runner: { _ in nil })
        XCTAssertEqual(checks.count, GuestSmoke.checkCount)
    }
}

final class GuestSmokeScreenTests: XCTestCase {
    private func frame(_ pixels: [(UInt8, UInt8, UInt8)]) -> Data {
        var d = Data()
        for p in pixels {
            d.append(contentsOf: [p.0, p.1, p.2, 255])
        }
        return d
    }

    func testAllBlackRatioZero() {
        XCTAssertEqual(GuestSmoke.nonBlackRatio(rgba: frame(Array(repeating: (0, 0, 0), count: 4)), width: 2, height: 2), 0, accuracy: 1e-9)
    }

    func testHalfColoredRatioHalf() {
        let pixels: [(UInt8, UInt8, UInt8)] = [(255, 0, 0), (0, 0, 0), (0, 0, 0), (0, 0, 255)]
        XCTAssertEqual(GuestSmoke.nonBlackRatio(rgba: frame(pixels), width: 2, height: 2), 0.5, accuracy: 1e-9)
    }

    func testShortBufferCountsAsBlack() {
        XCTAssertEqual(GuestSmoke.nonBlackRatio(rgba: Data(count: 4), width: 2, height: 2), 0)
    }

    func testNearBlackThreshold() {
        // RGB=8 算黑（阈值 >8），RGB=9 算非黑
        XCTAssertEqual(GuestSmoke.nonBlackRatio(rgba: frame([(8, 8, 8)]), width: 1, height: 1), 0, accuracy: 1e-9)
        XCTAssertEqual(GuestSmoke.nonBlackRatio(rgba: frame([(9, 0, 0)]), width: 1, height: 1), 1, accuracy: 1e-9)
    }
}

final class SmokeReportStoreTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mango_smoke_\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func report(_ pass: Int, _ fail: Int) -> SmokeReport {
        SmokeReport(date: Date(), mode: "cold", port: 5555,
                    pass: pass, fail: fail, warn: 0,
                    checks: [.init(name: "引导状态", level: fail == 0 ? "pass" : "fail", detail: "x")],
                    screenNonBlackRatio: 0.42, screenshotFile: nil)
    }

    func testSaveLoadRoundtrip() {
        let r = report(8, 0)
        XCTAssertNotNil(SmokeReportStore.save(r, directory: dir))
        let loaded = SmokeReportStore.loadAll(directory: dir)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first, r)
    }

    func testPruneKeepsRecent() {
        // 错开时间戳构造不同文件名（同秒会互相覆盖）
        for i in 0 ..< (SmokeReportStore.keepCount + 3) {
            let r = SmokeReport(date: Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + i * 10)),
                                mode: "cold", port: 5555, pass: 8, fail: 0, warn: 0,
                                checks: [], screenNonBlackRatio: nil, screenshotFile: nil)
            SmokeReportStore.save(r, directory: dir)
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" } ?? []
        XCTAssertEqual(files.count, SmokeReportStore.keepCount)
        XCTAssertEqual(SmokeReportStore.loadAll(directory: dir).count, SmokeReportStore.keepCount)
    }

    func testLoadEmptyDirectory() {
        XCTAssertTrue(SmokeReportStore.loadAll(directory: dir).isEmpty)
    }
}

final class GuestSmokeTraceTests: XCTestCase {
    func testTailReturnsLastLines() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("trace_\(UUID().uuidString).log")
        let content = (0 ..< 50).map { "line \($0)" }.joined(separator: "\n")
        try? content.write(to: url, atomically: true, encoding: .utf8)
        let tail = GuestSmoke.tailTouchTrace(url: url, lines: 10)
        XCTAssertNotNil(tail)
        XCTAssertTrue(tail?.contains("line 49") ?? false)
        XCTAssertFalse(tail?.contains("line 10\n") ?? true) // 前 40 行不该出现（line 10 之后的 11-39）
        try? FileManager.default.removeItem(at: url)
    }

    func testTailMissingFileReturnsNil() {
        XCTAssertNil(GuestSmoke.tailTouchTrace(
            url: URL(fileURLWithPath: "/nope/\(UUID().uuidString).log")))
    }
}
