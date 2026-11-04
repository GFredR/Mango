import XCTest
import Foundation
@testable import Mango

final class GBASaveSlotStoreTests: XCTestCase {
    func testSlotsIndependent() {
        var store = GBASaveSlotStore()
        let d0 = Data([0, 0])
        let d1 = Data([1, 1])
        store.save(d0, slot: 0)
        store.save(d1, slot: 1)
        XCTAssertEqual(store.load(0), d0)
        XCTAssertEqual(store.load(1), d1)
        XCTAssertTrue(store.isFilled(0))
        XCTAssertFalse(store.isFilled(2))
    }

    func testOverwrite() {
        var store = GBASaveSlotStore()
        store.save(Data([9]), slot: 0)
        store.save(Data([7]), slot: 0)
        XCTAssertEqual(store.load(0), Data([7]))
    }

    func testSlotCount() {
        XCTAssertEqual(GBASaveSlotStore.count, 4)
    }
}

final class GBAHistoryStoreTests: XCTestCase {
    var tmp: URL!

    override func setUp() {
        super.setUp()
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("mango_hist_\(UUID().uuidString).json")
    }

    override func tearDown() {
        if let tmp { try? FileManager.default.removeItem(at: tmp) }
        super.tearDown()
    }

    func testAddDedupesAndOrders() {
        let h = GBAHistoryStore(fileURL: tmp)
        let a = URL(fileURLWithPath: "/tmp/a.gba")
        let b = URL(fileURLWithPath: "/tmp/b.gba")
        h.addRecent(a)
        h.addRecent(b)
        h.addRecent(a)
        XCTAssertEqual(h.recents, [a, b])
    }

    func testFavoriteToggle() {
        let h = GBAHistoryStore(fileURL: tmp)
        let a = URL(fileURLWithPath: "/tmp/a.gba")
        XCTAssertFalse(h.isFavorite(a))
        h.toggleFavorite(a)
        XCTAssertTrue(h.isFavorite(a))
        h.toggleFavorite(a)
        XCTAssertFalse(h.isFavorite(a))
    }

    func testPersistRoundtrip() {
        let h = GBAHistoryStore(fileURL: tmp)
        let a = URL(fileURLWithPath: "/tmp/a.gba")
        let b = URL(fileURLWithPath: "/tmp/b.gba")
        h.addRecent(a)
        h.addRecent(b)
        h.toggleFavorite(b)

        let h2 = GBAHistoryStore(fileURL: tmp)
        XCTAssertEqual(h2.recents, [b, a])
        XCTAssertTrue(h2.isFavorite(b))
        XCTAssertFalse(h2.isFavorite(a))
    }

    func testCap() {
        let h = GBAHistoryStore(fileURL: tmp)
        for i in 0 ..< (GBAHistoryStore.maxRecent + 5) {
            h.addRecent(URL(fileURLWithPath: "/tmp/rom\(i).gba"))
        }
        XCTAssertLessThanOrEqual(h.recents.count, GBAHistoryStore.maxRecent)
    }
}

final class GBASettingsTests: XCTestCase {
    var tmp: URL!

    override func setUp() {
        super.setUp()
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("mango_settings_\(UUID().uuidString).json")
    }

    override func tearDown() {
        if let tmp { try? FileManager.default.removeItem(at: tmp) }
        super.tearDown()
    }

    func testDefault() {
        let s = GBASettings.default
        XCTAssertEqual(s.scalingMode, .fit)
        XCTAssertEqual(s.filter, .nearest)
        XCTAssertTrue(s.audioEnabled)
        XCTAssertEqual(s.defaultSaveSlot, 0)
    }

    func testRoundtrip() {
        var s = GBASettings.default
        s.scalingMode = .integer2x
        s.filter = .scanline
        s.audioEnabled = false
        s.defaultSaveSlot = 2
        s.save(to: tmp)

        let loaded = GBASettings.load(from: tmp)
        XCTAssertEqual(loaded, s)
    }

    func testMissingFileFallsBackToDefault() {
        let loaded = GBASettings.load(from: URL(fileURLWithPath: "/nope/\(UUID().uuidString).json"))
        XCTAssertEqual(loaded, .default)
    }
}

final class GBAImageTests: XCTestCase {
    func testPngConversion() {
        let w = 2, h = 2
        var rgba = Data(count: w * h * 4)
        for i in 0 ..< (w * h) {
            let o = i * 4
            rgba[o] = 255; rgba[o + 1] = 0; rgba[o + 2] = 0; rgba[o + 3] = 255
        }
        let frame = GBACoreFrame(width: w, height: h, rgba: rgba)
        guard let png = GBAImage.png(from: frame) else {
            XCTFail("PNG 转换应成功")
            return
        }
        let sig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        XCTAssertEqual(Array(png.prefix(8)), sig)
    }

    func testPngRejectsShortBuffer() {
        let frame = GBACoreFrame(width: 2, height: 2, rgba: Data(count: 4))
        XCTAssertNil(GBAImage.png(from: frame))
    }
}
