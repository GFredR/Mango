import Foundation

/// GBA 缩放模式（整数倍 / 自适应）。
enum GBAScalingMode: Int, Codable, CaseIterable, Identifiable {
    case fit = 0
    case integer1x = 1
    case integer2x = 2
    case integer3x = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .fit: return "自适应窗口"
        case .integer1x: return "1× 整数"
        case .integer2x: return "2× 整数"
        case .integer3x: return "3× 整数"
        }
    }
}

/// GBA 像素滤镜（接入 Metal 渲染后生效，此处仅持久化偏好）。
enum GBAScalingFilter: Int, Codable, CaseIterable, Identifiable {
    case nearest = 0
    case bilinear = 1
    case scanline = 2

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .nearest: return "最近邻（像素风）"
        case .bilinear: return "双线性（平滑）"
        case .scanline: return "扫描线（CRT）"
        }
    }
}

/// GBA 设置（Codable，落盘 JSON）。
struct GBASettings: Codable, Equatable {
    var scalingMode: GBAScalingMode = .fit
    var filter: GBAScalingFilter = .nearest
    var audioEnabled: Bool = true
    var defaultSaveSlot: Int = 0

    static let `default` = GBASettings()

    func save(to url: URL) {
        if let data = try? JSONEncoder().encode(self) {
            try? data.write(to: url)
        }
    }

    static func load(from url: URL) -> GBASettings {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(GBASettings.self, from: data) else {
            return .default
        }
        return s
    }

    /// 从默认设置文件（App Support/Mango/gba/settings.json）载入。
    static func load() -> GBASettings {
        load(from: AppPaths.gbaSettingsFile)
    }
}
