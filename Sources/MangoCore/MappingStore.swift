import Foundation

/// 键位映射档案仓库：JSON 持久化 + 激活档案管理。
/// M3 简化决策：不经 InputBridge APK（guest 侧注入），命中绑定后从主机侧
/// 经 QMP 直接注入触摸——通道已由触摸管线打通，少一个 guest 组件少一类故障。
@MainActor
public final class MappingStore: ObservableObject {
    @Published public private(set) var profiles: [MappingProfile] = []
    /// 激活档案（nil = 不启用映射，按键全部走普通 keysym 转发）
    @Published public var activeProfileID: UUID?

    private let fileURL: URL
    private let queue = DispatchQueue(label: "mango.mappingstore")

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = AppPaths.baseDirectory
                .appendingPathComponent("mappings.json")
        }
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

    public func deleteProfile(id: UUID) {
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = profiles.first?.id }
        save()
    }

    // MARK: - 持久化（原子写）

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([MappingProfile].self, from: data) else {
            return
        }
        profiles = decoded
    }

    private func save() {
        let url = fileURL
        let snapshot = profiles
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
