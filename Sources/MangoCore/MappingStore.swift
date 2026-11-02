import Foundation

/// 持久化文件格式（v2）。v1 直接是 `[MappingProfile]`，无 schemaVersion / activeProfileID，
/// `load()` 会识别并迁移。
private struct MappingStoreFile: Codable {
    var schemaVersion: Int
    var activeProfileID: UUID?
    var profiles: [MappingProfile]
}

@MainActor
public final class MappingStore: ObservableObject {
    private static let currentSchemaVersion = 2
    /// M3 简化决策：不经 InputBridge APK（guest 侧注入），命中绑定后从主机侧
    /// 经 QMP 直接注入触摸——通道已由触摸管线打通，少一个 guest 组件少一类故障。
    @Published public private(set) var profiles: [MappingProfile] = []
    /// 激活档案（nil = 不启用映射，按键全部走普通 keysym 转发）
    @Published public var activeProfileID: UUID?
    /// 映射总开关（默认开）。关 → 所有映射停用，WASD 等退回普通按键转发。
    /// 持久化到 UserDefaults，避免与档案 JSON 混在一起。
    @Published public var mappingEnabled: Bool = true {
        didSet { UserDefaults.standard.set(mappingEnabled, forKey: Self.enabledKey) }
    }
    private static let enabledKey = "mango.mapping.enabled"

    private let fileURL: URL
    private let seedDefaultIfEmpty: Bool
    private let queue = DispatchQueue(label: "mango.mappingstore")

    /// - Parameters:
    ///   - fileURL: 持久化文件位置；缺省走 AppPaths 默认路径（生产）
    ///   - seedDefaultIfEmpty: 首次启动且无任何档案时，是否自动播种含 WASD 摇杆的默认档案。
    ///     测试传显式临时 URL 时置 false，避免与生产播种行为耦合。
    public init(fileURL: URL? = nil, seedDefaultIfEmpty: Bool = true) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = AppPaths.baseDirectory
                .appendingPathComponent("mappings.json")
        }
        self.seedDefaultIfEmpty = seedDefaultIfEmpty
        self.mappingEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        load()
    }

    /// 命中查询：激活档案里找 keyCode 绑定
    public func binding(forKeyCode keyCode: Int) -> Binding? {
        guard let id = activeProfileID,
              let profile = profiles.first(where: { $0.id == id }) else { return nil }
        return profile.bindings.first {
            if case .keyCode(let code) = $0.source, code == keyCode { return true }
            return false
        }
    }

    public func upsertProfile(_ profile: MappingProfile) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        if activeProfileID == nil { activeProfileID = profile.id }
        save()
    }

    /// 按前台包名解析应激活的档案：
    /// 1) 精确匹配某个档案的 packageBound；2) 否则回退到全局默认（packageBound == nil）；
    /// 3) 全是包名绑定且无匹配 → 返回 nil（映射关闭，不强行激活任意档案）。
    /// 大小写不敏感（包名在 dumpsys 中偶见大小写差异）。
    public func profileID(forForegroundPackage pkg: String?) -> UUID? {
        if let pkg {
            let lower = pkg.lowercased()
            if let hit = profiles.first(where: { ($0.packageBound ?? "").lowercased() == lower }) {
                return hit.id
            }
        }
        if let global = profiles.first(where: { $0.packageBound == nil }) {
            return global.id
        }
        return nil
    }

    /// 全局默认档案（未绑定任何应用、且排在最前的那个）。UI 用来提示「这个档案对所有应用生效」。
    public var globalDefaultProfileID: UUID? {
        profiles.first(where: { $0.packageBound == nil })?.id
    }

    public func deleteProfile(id: UUID) {
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = profiles.first?.id }
        save()
    }

    // MARK: - 持久化（原子写 + 版本迁移）

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else {
            seedIfEmpty()
            return
        }
        // 新格式（v2+）：含 schemaVersion / activeProfileID / profiles
        if let decoded = try? JSONDecoder().decode(MappingStoreFile.self, from: data) {
            profiles = decoded.profiles
            activeProfileID = decoded.activeProfileID
            if activeProfileID == nil { activeProfileID = profiles.first?.id }
            return
        }
        // 旧格式（v1）：直接是 [MappingProfile]，无全局默认概念 → 迁移
        if let decoded = try? JSONDecoder().decode([MappingProfile].self, from: data), !decoded.isEmpty {
            profiles = decoded
            migrateOldStore()
            return
        }
        seedIfEmpty()
    }

    /// 首次启动（或无有效档案）：播种两个档案，对应「按应用开关摇杆」的默认心智模型——
    /// · 日常（无摇杆）：全局默认（packageBound==nil 且排在最前），所有未绑定应用都走它；
    /// · 游戏摇杆（WASD）：带左摇杆，但不绑定任何应用 → 不会自动启用，需用户在前台游戏里一键绑定。
    private func seedIfEmpty() {
        guard seedDefaultIfEmpty else {
            if activeProfileID == nil { activeProfileID = profiles.first?.id }
            return
        }
        let daily = MappingProfile(name: "日常（无摇杆）")
        let game = Self.makeGameJoystickProfile()
        profiles = [daily, game]
        activeProfileID = daily.id
        save()
    }

    /// 旧 store 迁移：保证存在一个「全局默认（无摇杆）」档案，使「按应用开关摇杆」的心智成立。
    /// 桌面/其它 App 走它（无摇杆），进游戏自动切到绑定的游戏摇杆档案。
    /// 若已存在「无摇杆且未绑定」的全局默认档案则不重复添加。
    private func migrateOldStore() {
        ensureDailyDefault()
    }

    /// 确保存在一个「全局默认（无摇杆）」档案（packageBound==nil 且不含摇杆）。已存在则不动。
    private func ensureDailyDefault() {
        let hasDaily = profiles.contains { $0.packageBound == nil && $0.joystickBindings.isEmpty }
        guard !hasDaily else {
            if activeProfileID == nil { activeProfileID = profiles.first?.id }
            return
        }
        let daily = MappingProfile(name: "日常（无摇杆）")
        profiles.insert(daily, at: 0)
        if activeProfileID == nil { activeProfileID = daily.id }
        save()
    }

    /// 恢复默认键位：清空全部档案，重新播种双档案（日常无摇杆 + 游戏摇杆 WASD），并激活日常。
    /// 供编辑器「恢复默认键位」按钮使用，规避误删/改坏后映射静默全关的死局。
    public func resetToDefaults() {
        let daily = MappingProfile(name: "日常（无摇杆）")
        let game = Self.makeGameJoystickProfile()
        profiles = [daily, game]
        activeProfileID = daily.id
        save()
    }

    /// 游戏摇杆档案：一个 WASD 预置的左摇杆（W 上 / A 左 / S 下 / D 右），中心偏左下、半径适中。
    /// 注意：此档案不绑定任何应用（packageBound==nil 但排在全局默认之后），
    /// 必须用户在前台游戏里一键绑定后才会自动启用——对应「按应用开关摇杆」诉求。
    private static func makeGameJoystickProfile() -> MappingProfile {
        let joystick = JoystickBinding(
            name: "左摇杆 (WASD)",
            cx: 0.15, cy: 0.8, radius: 0.12,
            assignments: JoystickBinding.wasdPreset
        )
        return MappingProfile(
            name: "游戏摇杆（WASD）",
            joystickBindings: [joystick]
        )
    }

    private func save() {
        let url = fileURL
        let snapshot = MappingStoreFile(
            schemaVersion: Self.currentSchemaVersion,
            activeProfileID: activeProfileID,
            profiles: profiles
        )
        queue.async {
            do {
                let dir = url.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: url, options: .atomic)
            } catch {
                NSLog("MappingStore save failed: \(error.localizedDescription)")
            }
        }
    }
}
