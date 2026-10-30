import XCTest
@testable import Mango

/// 摇杆方向合成纯函数测试
final class JoystickMathTests: XCTestCase {
    func testSingleUp() {
        let dirs = JoystickMath.activeDirections(heldKeys: [13], assignments: JoystickBinding.wasdPreset)
        XCTAssertEqual(dirs, [.up])
        let v = JoystickMath.resultant(dirs)!
        XCTAssertEqual(v.x, 0, accuracy: 1e-9)
        XCTAssertEqual(v.y, -1, accuracy: 1e-9)
    }

    func testUpDownCancel() {
        XCTAssertNil(JoystickMath.resultant([.up, .down]))
    }

    func testLeftRightCancel() {
        XCTAssertNil(JoystickMath.resultant([.left, .right]))
    }

    func testDiagonalNormalized() {
        let v = JoystickMath.resultant([.up, .right])!
        let expected = 1 / sqrt(2)
        XCTAssertEqual(v.x, expected, accuracy: 1e-9)
        XCTAssertEqual(v.y, -expected, accuracy: 1e-9)
        let mag = sqrt(v.x * v.x + v.y * v.y)
        XCTAssertEqual(mag, 1, accuracy: 1e-9)
    }

    func testEmptyNil() {
        XCTAssertNil(JoystickMath.resultant([]))
        XCTAssertTrue(
            JoystickMath.activeDirections(heldKeys: [], assignments: JoystickBinding.wasdPreset).isEmpty
        )
    }

    func testUnrelatedKeyIgnored() {
        let dirs = JoystickMath.activeDirections(heldKeys: [55], assignments: JoystickBinding.wasdPreset)
        XCTAssertTrue(dirs.isEmpty)
    }
}
