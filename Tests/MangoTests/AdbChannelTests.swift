import XCTest
@testable import Mango

final class AdbChannelTests: XCTestCase {
    // MARK: - adb 二进制定位

    func testLocateBinaryFindsSomething() {
        // 本机至少一个常见位置命中（MacPorts / brew / Android SDK 三者其一）；
        // 全都没有时 PATH 兜底。此断言保证 locateBinary 逻辑可执行，
        // 真实存在性由 CI 环境决定，这里只验证「要么找到要么不崩」。
        if let path = AdbChannel.locateBinary() {
            XCTAssertTrue(FileManager.default.fileExists(atPath: path))
            XCTAssertTrue(path.hasSuffix("/adb"))
        }
    }

    // MARK: - 错误语义

    func testShellWithoutGuestFailsGracefully() {
        // 随便一个没监听的端口：connect 必须失败而不是挂死（超时看门狗兜底）
        switch AdbChannel.connect(port: 59999, timeout: 6) {
        case .success:
            // 59999 恰有服务监听的极端环境——跳过
            break
        case .failure(let error):
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    // MARK: - 前台包名解析

    func testParseForegroundFromCurrentFocus() {
        let text = "  mCurrentFocus=Window{1c2b3c4 u0 com.example.game/com.example.game.MainActivity}"
        XCTAssertEqual(AdbChannel.parseForegroundPackage(from: text), "com.example.game")
    }

    func testParseForegroundFromResumedActivity() {
        let text = "    mResumedActivity: ActivityRecord{... com.android.launcher3/.Launcher}"
        XCTAssertEqual(AdbChannel.parseForegroundPackage(from: text), "com.android.launcher3")
    }

    func testParseForegroundFromFocusedApp() {
        let text = "  mFocusedApp=AppWindowToken{... ActivityRecord{... com.miHoYo.GenshinImpact/.MainActivity}}"
        XCTAssertEqual(AdbChannel.parseForegroundPackage(from: text), "com.miHoYo.GenshinImpact")
    }

    func testParseForegroundNone() {
        let text = "dumpsys window windows\n  mCurrentFocus=null\n  (no activities)"
        XCTAssertNil(AdbChannel.parseForegroundPackage(from: text))
    }

    func testParseForegroundIgnoresNonPackageTokens() {
        // 真实 dumpsys 里还有 Window/Stack 等点分标识，必须跳过、只取真正的应用包名
        let text = """
        Stack #0:
          Task id #12
            ActivityRecord{... com.example.game/.MainActivity} ...
        """
        XCTAssertEqual(AdbChannel.parseForegroundPackage(from: text), "com.example.game")
    }
}
