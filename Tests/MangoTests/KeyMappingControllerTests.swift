import XCTest
@testable import Mango

/// 注入调用记录器（用于断言控制器发出的指针事件序列）
private final class CallLog {
    var items: [(Double, Double, Bool?)] = []
}

/// M3.5 键位映射控制器：tap/swipe/joystick 路由与注入调用序列
@MainActor
final class KeyMappingControllerTests: XCTestCase {
    private func makeController() -> (KeyMappingController, CallLog) {
        let c = KeyMappingController()
        let log = CallLog()
        c.sendPointer = { [log] nx, ny, down in
            log.items.append((nx, ny, down))
        }
        return (c, log)
    }

    func testTapInjection() {
        let (c, log) = makeController()
        var profile = MappingProfile(name: "t")
        profile.bindings = [Binding(source: .keyCode(13), target: .tap(x: 0.5, y: 0.5))]
        c.setProfile(bindings: profile.bindings, joysticks: [])

        XCTAssertTrue(c.handleKeyDown(13))
        XCTAssertEqual(log.items.count, 2)
        XCTAssertEqual(log.items[0].2, true)   // begin
        XCTAssertEqual(log.items[1].2, false)  // end
        // 非映射键不消费
        XCTAssertFalse(c.handleKeyDown(99))
    }

    func testJoystickHoldAndRelease() {
        let (c, log) = makeController()
        var jb = JoystickBinding(name: "j", cx: 0.15, cy: 0.8, radius: 0.12)
        jb.assignments = [.up: 13, .left: 0, .down: 1, .right: 2]
        c.setProfile(bindings: [], joysticks: [jb])

        XCTAssertTrue(c.handleKeyDown(13))           // 按 W（上）
        XCTAssertEqual(log.items.count, 2)
        XCTAssertEqual(log.items[0].2, true)    // begin 在中心
        XCTAssertEqual(log.items[1].2, nil)      // move
        XCTAssertEqual(log.items[1].0, 0.15, accuracy: 1e-9)
        XCTAssertEqual(log.items[1].1, 0.8 - 0.12, accuracy: 1e-9)

        log.items.removeAll()
        XCTAssertTrue(c.handleKeyUp(13))             // 松开 W
        XCTAssertEqual(log.items.count, 1)
        XCTAssertEqual(log.items[0].2, false)    // 抬起
    }

    func testJoystickDiagonal() {
        let (c, log) = makeController()
        var jb = JoystickBinding(cx: 0.15, cy: 0.8, radius: 0.12)
        jb.assignments = [.up: 13, .right: 2]
        c.setProfile(bindings: [], joysticks: [jb])

        _ = c.handleKeyDown(13)
        log.items.removeAll()
        _ = c.handleKeyDown(2)                       // 加 D → 右上
        XCTAssertEqual(log.items.count, 1)
        XCTAssertEqual(log.items[0].2, nil)
        let expected = 0.12 * (1 / sqrt(2))
        XCTAssertEqual(log.items[0].0, 0.15 + expected, accuracy: 1e-3)
        XCTAssertEqual(log.items[0].1, 0.8 - expected, accuracy: 1e-3)
    }

    func testSwipeReturnsConsumed() {
        let (c, log) = makeController()
        var profile = MappingProfile(name: "s")
        profile.bindings = [Binding(source: .keyCode(49),
            target: .swipe(x1: 0.1, y1: 0.1, x2: 0.9, y2: 0.9, durationMs: 0))]
        c.setProfile(bindings: profile.bindings, joysticks: [])

        XCTAssertTrue(c.handleKeyDown(49))
        XCTAssertGreaterThanOrEqual(log.items.count, 1)
        XCTAssertEqual(log.items[0].2, true)     // begin
    }

    func testResetLiftsJoystick() {
        let (c, log) = makeController()
        var jb = JoystickBinding(cx: 0.15, cy: 0.8, radius: 0.12)
        jb.assignments = [.up: 13]
        c.setProfile(bindings: [], joysticks: [jb])
        _ = c.handleKeyDown(13)
        log.items.removeAll()
        c.reset()
        // reset 抬起：down:false
        XCTAssertEqual(log.items.count, 1)
        XCTAssertEqual(log.items[0].2, false)
        // 松开已被清空，keyUp 不再消费
        XCTAssertFalse(c.handleKeyUp(13))
    }
}
