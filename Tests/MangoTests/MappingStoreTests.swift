import XCTest
@testable import Mango

/// M3 键位映射仓库：持久化 round-trip / 命中查询 / 增删
@MainActor
final class MappingStoreTests: XCTestCase {
    private var tempURL: URL!
    private var store: MappingStore!

    override func setUp() async throws {
        tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mango-mapping-test-\(UUID().uuidString).json")
        // 显式临时 URL 关闭播种，保持既有用例「空店」前提不变
        store = MappingStore(fileURL: tempURL, seedDefaultIfEmpty: false)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempURL)
    }

    func testEmptyStoreReturnsNoBinding() {
        XCTAssertNil(store.binding(forKeyCode: 13))
        XCTAssertTrue(store.profiles.isEmpty)
    }

    /// 首次启动（默认路径）应播种两个档案：日常（无摇杆，全局默认）+ 游戏摇杆（WASD，待绑定）
    func testFreshStoreSeedsTwoProfiles() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mango-seed-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let seeded = MappingStore(fileURL: url, seedDefaultIfEmpty: true)
        XCTAssertEqual(seeded.profiles.count, 2, "首次启动播种两个档案")
        let daily = seeded.profiles[0]
        let game = seeded.profiles[1]
        XCTAssertEqual(daily.name, "日常（无摇杆）")
        XCTAssertTrue(daily.joystickBindings.isEmpty, "日常档案无摇杆")
        XCTAssertNil(daily.packageBound, "日常 = 全局默认（未绑定）")
        XCTAssertEqual(seeded.globalDefaultProfileID, daily.id, "全局默认是日常档案")
        XCTAssertEqual(game.name, "游戏摇杆（WASD）")
        XCTAssertEqual(game.joystickBindings.count, 1, "游戏档案含一个默认摇杆")
        XCTAssertEqual(game.joystickBindings[0].assignments, JoystickBinding.wasdPreset,
                       "默认摇杆使用 WASD 预置（W 上 / A 左 / S 下 / D 右）")
        XCTAssertNil(game.packageBound, "游戏档案初始未绑定（需用户一键绑定后才自动启用）")
        XCTAssertNotNil(seeded.activeProfileID, "默认档案自动激活")
    }

    func testUpsertAddsAndUpdates() {
        var profile = MappingProfile(name: "测试档案")
        profile.bindings.append(Binding(source: .keyCode(13), target: .tap(x: 0.5, y: 0.5)))
        store.upsertProfile(profile)
        XCTAssertEqual(store.profiles.count, 1)
        XCTAssertEqual(store.activeProfileID, profile.id, "首个档案自动激活")

        profile.bindings.append(Binding(source: .keyCode(0), target: .tap(x: 0.1, y: 0.2)))
        store.upsertProfile(profile)
        XCTAssertEqual(store.profiles.count, 1, "同 id 覆盖")
        XCTAssertEqual(store.profiles[0].bindings.count, 2)
    }

    func testBindingHitAndMiss() {
        var profile = MappingProfile(name: "测试")
        profile.bindings.append(Binding(source: .keyCode(13), target: .tap(x: 0.5, y: 0.5)))
        store.upsertProfile(profile)

        let hit = store.binding(forKeyCode: 13)
        XCTAssertNotNil(hit)
        if case .tap(let x, let y) = hit?.target {
            XCTAssertEqual(x, 0.5, accuracy: 0.0001)
            XCTAssertEqual(y, 0.5, accuracy: 0.0001)
        } else {
            XCTFail("目标应为 tap")
        }
        XCTAssertNil(store.binding(forKeyCode: 99), "未绑定键不命中")
    }

    func testNoActiveProfileMeansNoBinding() {
        var profile = MappingProfile(name: "测试")
        profile.bindings.append(Binding(source: .keyCode(13), target: .tap(x: 0.5, y: 0.5)))
        store.upsertProfile(profile)
        store.activeProfileID = nil
        XCTAssertNil(store.binding(forKeyCode: 13), "停用映射后不命中")
    }

    func testDeleteProfileDeactivatesAndFallsBack() {
        var p1 = MappingProfile(name: "一")
        p1.bindings.append(Binding(source: .keyCode(13), target: .tap(x: 0.5, y: 0.5)))
        store.upsertProfile(p1)
        var p2 = MappingProfile(name: "二")
        p2.bindings.append(Binding(source: .keyCode(0), target: .tap(x: 0.1, y: 0.1)))
        store.upsertProfile(p2)

        store.deleteProfile(id: p1.id)
        XCTAssertEqual(store.profiles.count, 1)
        XCTAssertEqual(store.activeProfileID, p2.id, "删除激活档案后回退到剩余档案")

        store.deleteProfile(id: p2.id)
        XCTAssertNil(store.binding(forKeyCode: 0), "全删后无命中")
    }

    func testPersistenceRoundTrip() {
        var profile = MappingProfile(name: "持久化", packageBound: "com.example.game")
        profile.bindings = [
            Binding(source: .keyCode(13), target: .tap(x: 0.25, y: 0.75)),
            Binding(source: .keyCode(49), target: .swipe(x1: 0.1, y1: 0.1, x2: 0.9, y2: 0.9, durationMs: 300)),
        ]
        store.upsertProfile(profile)

        // 新实例从同一文件读回（save 是异步原子写，轮询等落盘）
        let url = tempURL!
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, (try? Data(contentsOf: url)) == nil {
            Thread.sleep(forTimeInterval: 0.05)
        }
        let reloaded = MappingStore(fileURL: url)
        XCTAssertEqual(reloaded.profiles.count, 1)
        XCTAssertEqual(reloaded.profiles[0].name, "持久化")
        XCTAssertEqual(reloaded.profiles[0].packageBound, "com.example.game")
        XCTAssertEqual(reloaded.profiles[0].bindings.count, 2)
        if case .keyCode(let code) = reloaded.profiles[0].bindings[0].source {
            XCTAssertEqual(code, 13)
        } else {
            XCTFail("round-trip 后 source 类型丢失")
        }
        if case .tap(let x, let y) = reloaded.profiles[0].bindings[0].target {
            XCTAssertEqual(x, 0.25, accuracy: 0.0001)
            XCTAssertEqual(y, 0.75, accuracy: 0.0001)
        } else {
            XCTFail("round-trip 后 target 类型丢失")
        }
    }

    /// 按前台包名解析应激活档案：精确匹配 → 全局默认(packageBound==nil) → 全绑定无匹配则 nil
    func testProfileIDForForegroundPackage() {
        var global = MappingProfile(name: "全局默认")
        store.upsertProfile(global)
        var game = MappingProfile(name: "游戏", packageBound: "com.example.game")
        store.upsertProfile(game)

        // 1) 精确匹配（大小写不敏感）
        XCTAssertEqual(store.profileID(forForegroundPackage: "com.example.GAME"), game.id)
        // 2) 无匹配 → 回退全局默认
        XCTAssertEqual(store.profileID(forForegroundPackage: "com.other.app"), global.id)
        // 3) 桌面/Launcher（nil）→ 全局默认
        XCTAssertEqual(store.profileID(forForegroundPackage: nil), global.id)
    }

    func testGlobalDefaultProfileIDIsFirstUnbound() {
        // 全部绑定 → 无全局默认
        var a = MappingProfile(name: "A", packageBound: "com.a")
        store.upsertProfile(a)
        var b = MappingProfile(name: "B", packageBound: "com.b")
        store.upsertProfile(b)
        XCTAssertNil(store.globalDefaultProfileID, "全绑定时无全局默认")

        // 新增一个未绑定档案（排在最前）→ 成为全局默认
        var global = MappingProfile(name: "全局默认")
        store.upsertProfile(global)
        XCTAssertEqual(store.globalDefaultProfileID, global.id)
    }

    func testProfileIDNoMatchWhenAllBound() {
        // 全是包名绑定且无匹配 → 映射关闭（nil），不强行激活任意档案
        var a = MappingProfile(name: "A", packageBound: "com.a")
        store.upsertProfile(a)
        var b = MappingProfile(name: "B", packageBound: "com.b")
        store.upsertProfile(b)
        XCTAssertNil(store.profileID(forForegroundPackage: "com.c"))
        XCTAssertEqual(store.profileID(forForegroundPackage: "com.a"), a.id)
    }

    func testJoystickBindingRoundTrip() {
        var profile = MappingProfile(name: "摇杆档案")
        var jb = JoystickBinding(name: "移动", cx: 0.2, cy: 0.7, radius: 0.15)
        jb.assignments = [.up: 13, .left: 0, .down: 1, .right: 2]
        profile.joystickBindings = [jb]
        store.upsertProfile(profile)

        let url = tempURL!
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, (try? Data(contentsOf: url)) == nil {
            Thread.sleep(forTimeInterval: 0.05)
        }
        let reloaded = MappingStore(fileURL: url)
        XCTAssertEqual(reloaded.profiles[0].joystickBindings.count, 1)
        let r = reloaded.profiles[0].joystickBindings[0]
        XCTAssertEqual(r.cx, 0.2, accuracy: 1e-9)
        XCTAssertEqual(r.cy, 0.7, accuracy: 1e-9)
        XCTAssertEqual(r.radius, 0.15, accuracy: 1e-9)
        XCTAssertEqual(r.assignments[.up], 13)
        XCTAssertEqual(r.assignments[.left], 0)
        XCTAssertEqual(r.assignments[.down], 1)
        XCTAssertEqual(r.assignments[.right], 2)
    }

    /// 旧格式（v1，直接是 [MappingProfile]）读取时应迁移：补一个「日常（无摇杆）」全局默认在最前
    func testMigrateOldStorePrependsDaily() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mango-migrate-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let old = MappingProfile(name: "默认（WASD 摇杆）")
        var jb = JoystickBinding(name: "左摇杆", cx: 0.15, cy: 0.8, radius: 0.12)
        jb.assignments = JoystickBinding.wasdPreset
        var oldP = old
        oldP.joystickBindings = [jb]
        let data = try! JSONEncoder().encode([oldP])
        try! data.write(to: url)

        let migrated = MappingStore(fileURL: url, seedDefaultIfEmpty: true)
        XCTAssertEqual(migrated.profiles.count, 2, "迁移后补一个日常默认，共 2 个")
        XCTAssertEqual(migrated.profiles[0].name, "日常（无摇杆）")
        XCTAssertTrue(migrated.profiles[0].joystickBindings.isEmpty, "日常 = 无摇杆")
        XCTAssertEqual(migrated.activeProfileID, migrated.profiles[0].id, "迁移后激活日常默认")
    }

    func testResetToDefaults() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mango-reset-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = MappingStore(fileURL: url, seedDefaultIfEmpty: true)
        var custom = MappingProfile(name: "我的配置", packageBound: "com.x")
        custom.bindings.append(Binding(source: .keyCode(13), target: .tap(x: 0.5, y: 0.5)))
        store.upsertProfile(custom)
        XCTAssertEqual(store.profiles.count, 3, "种子 2 + 自定义 1")

        store.resetToDefaults()
        XCTAssertEqual(store.profiles.count, 2, "恢复默认回到双档案")
        XCTAssertEqual(store.profiles[0].name, "日常（无摇杆）")
        XCTAssertTrue(store.profiles[0].joystickBindings.isEmpty)
        XCTAssertEqual(store.profiles[1].name, "游戏摇杆（WASD）")
        XCTAssertEqual(store.activeProfileID, store.profiles[0].id, "恢复后激活日常默认")
    }
}
