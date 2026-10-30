import XCTest
@testable import Mango

/// M4 APK 安装：纯函数层（拖放/选择过滤）单测。
/// 不依赖 adb / 真机——只验证「从一堆 URL 里正确筛出 .apk」这一可单测的逻辑。
final class ApkInstallTests: XCTestCase {

    private func url(_ name: String) -> URL {
        URL(fileURLWithPath: "/tmp/\(name)")
    }

    func testExtractApkURLs_filtersByExtension() {
        let urls = [
            url("game.apk"),
            url("readme.txt"),
            url("photo.png"),
            url("app.APK"),          // 大写扩展名也应纳入
            url("data.zip"),
            url("installer.Apk"),
        ]
        let result = VMProcessManager.extractApkURLs(from: urls)
        XCTAssertEqual(result.map { $0.lastPathComponent }.sorted(),
                       ["app.APK", "game.apk", "installer.Apk"])
    }

    func testExtractApkURLs_emptyInput() {
        XCTAssertTrue(VMProcessManager.extractApkURLs(from: []).isEmpty)
    }

    func testExtractApkURLs_noApk() {
        let urls = [url("a.txt"), url("b.png"), url("c.json")]
        XCTAssertTrue(VMProcessManager.extractApkURLs(from: urls).isEmpty)
    }

    /// looksLikeApk 对不存在文件应返回 false（不崩溃）
    func testLooksLikeApk_missingFile() {
        XCTAssertFalse(VMProcessManager.looksLikeApk(at: url("ghost.apk")))
    }
}
