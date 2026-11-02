import XCTest
@testable import Mango

final class AppPathsTests: XCTestCase {

    func testPlainNameUnchanged() {
        XCTAssertEqual(AppPaths.safeDownloadName("com.example.app_123.apk"), "com.example.app_123.apk")
    }

    func testStripsDirectoryPrefix() {
        // 服务端给的绝对路径 → 只取 basename
        XCTAssertEqual(AppPaths.safeDownloadName("/etc/passwd"), "passwd")
        XCTAssertEqual(AppPaths.safeDownloadName("../../Library/LaunchAgents/evil.plist"), "evil.plist")
    }

    func testStripsNestedTraversal() {
        XCTAssertEqual(AppPaths.safeDownloadName("a/b/../../c.apk"), "c.apk")
        XCTAssertEqual(AppPaths.safeDownloadName("foo/../bar.apk"), "bar.apk")
    }

    func testStripsSlashesInsideName() {
        // lastPathComponent 已剥掉中间分隔符，结果是 basename
        XCTAssertEqual(AppPaths.safeDownloadName("weird/name.apk"), "name.apk")
    }

    func testEmptyAndDotFallbacks() {
        XCTAssertEqual(AppPaths.safeDownloadName(""), "download")
        XCTAssertEqual(AppPaths.safeDownloadName("."), "download")
        XCTAssertEqual(AppPaths.safeDownloadName(".."), "download")
        XCTAssertEqual(AppPaths.safeDownloadName("", defaultName: "fallback.bin"), "fallback.bin")
    }

    func testIsInsideDownloads() {
        let dir = AppPaths.downloadsDirectory
        XCTAssertTrue(AppPaths.isInsideDownloads(dir.appendingPathComponent("x.apk")))
        XCTAssertFalse(AppPaths.isInsideDownloads(dir.deletingLastPathComponent()))
    }
}
