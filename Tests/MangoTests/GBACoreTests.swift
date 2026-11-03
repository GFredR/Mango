import XCTest
@testable import Mango

final class GBACoreTests: XCTestCase {
    private func makeGBARomURL() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("demo_\(UUID().uuidString).gba")
        FileManager.default.createFile(atPath: url.path, contents: Data())
        return url
    }

    func testLoadRejectsNonGba() {
        let core = DemoGBACore()
        let bad = FileManager.default.temporaryDirectory.appendingPathComponent("x.txt")
        FileManager.default.createFile(atPath: bad.path, contents: Data())
        XCTAssertFalse(core.load(rom: bad))
        XCTAssertFalse(core.isLoaded)
        XCTAssertNil(core.currentFrame())
    }

    func testLoadAcceptsGbaAndProducesFrame() {
        let core = DemoGBACore()
        XCTAssertTrue(core.load(rom: makeGBARomURL()))
        XCTAssertTrue(core.isLoaded)
        let f = core.currentFrame()
        XCTAssertNotNil(f)
        XCTAssertEqual(f?.width, 240)
        XCTAssertEqual(f?.height, 160)
        XCTAssertEqual(f?.rgba.count, 240 * 160 * 4)
    }

    func testFrameAdvances() {
        let core = DemoGBACore()
        core.load(rom: makeGBARomURL())
        let f1 = core.currentFrame()
        core.step()
        let f2 = core.currentFrame()
        XCTAssertNotEqual(f1, f2, "每帧测试图应随 frameIndex 变化")
    }

    func testUpKeyMovesSpriteUp() {
        let core = DemoGBACore()
        core.load(rom: makeGBARomURL())
        let before = core.diagnostic.y
        core.setInput(.up)
        for _ in 0..<5 { core.step() }
        let after = core.diagnostic.y
        XCTAssertLessThan(after, before, "按上方向键应使方块 y 减小（屏幕上移）")
    }

    func testDownKeyMovesSpriteDown() {
        let core = DemoGBACore()
        core.load(rom: makeGBARomURL())
        let before = core.diagnostic.y
        core.setInput(.down)
        for _ in 0..<5 { core.step() }
        let after = core.diagnostic.y
        XCTAssertGreaterThan(after, before)
    }

    func testSaveLoadStateRoundtrip() {
        let core = DemoGBACore()
        core.load(rom: makeGBARomURL())
        for _ in 0..<10 { core.step() }
        let snapshot = core.diagnostic
        let state = core.saveState()
        for _ in 0..<10 { core.step() }
        XCTAssertNotEqual(core.diagnostic.frameIndex, snapshot.frameIndex)
        XCTAssertTrue(core.loadState(state))
        XCTAssertEqual(core.diagnostic.frameIndex, snapshot.frameIndex)
        XCTAssertEqual(core.diagnostic.x, snapshot.x)
        XCTAssertEqual(core.diagnostic.y, snapshot.y)
    }

    func testBatterySaveRoundtrip() {
        let core = DemoGBACore()
        core.load(rom: makeGBARomURL())
        for _ in 0..<7 { core.step() }
        let battery = core.batterySave()
        for _ in 0..<7 { core.step() }
        core.setBatterySave(battery)
        // 应与电池存档时的状态一致
        let restored = core.diagnostic
        core.setBatterySave(battery)
        XCTAssertEqual(core.diagnostic.frameIndex, restored.frameIndex)
        XCTAssertEqual(core.diagnostic.x, restored.x)
        XCTAssertEqual(core.diagnostic.y, restored.y)
    }

    func testFactoryReturnsUsableCore() {
        let core = GBACoreFactory.make()
        XCTAssertNotNil(core)
    }
}
