import Foundation

/// 键位映射档案：一组「输入源 → 屏幕目标」绑定，可绑定到特定包名。
/// M3 由映射编辑器读写、经 InputBridge 下发到 Guest。
public struct MappingProfile: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// 可选：绑定到某个 App 包名，为空则为全局默认
    public var packageBound: String?
    public var bindings: [Binding]
    /// 键盘 → 虚拟摇杆映射（M3.5）
    public var joystickBindings: [JoystickBinding]

    public init(id: UUID = UUID(),
                name: String,
                packageBound: String? = nil,
                bindings: [Binding] = [],
                joystickBindings: [JoystickBinding] = []) {
        self.id = id
        self.name = name
        self.packageBound = packageBound
        self.bindings = bindings
        self.joystickBindings = joystickBindings
    }
}

public struct Binding: Codable, Hashable, Sendable {
    public var source: InputSource
    public var target: TouchTarget

    public init(source: InputSource, target: TouchTarget) {
        self.source = source
        self.target = target
    }
}

/// 虚拟摇杆方向（屏幕坐标系：y 向下为正，故 up = 负 y）
public enum JoystickDirection: String, Codable, Hashable, Sendable, CaseIterable {
    case up, down, left, right
}

/// 键盘 → 虚拟摇杆映射（M3.5，提前自 M7）。
/// 与「一键一目标」的 Binding 不同，摇杆是一组方向键共享一个屏幕圆形区域，
/// 因此独立成数组，不塞进 Binding（否则无法表达多键→同一区域）。
/// - cx/cy：摇杆中心归一化坐标（0~1，原点左上）
/// - radius：摇杆最大偏移，归一化（按宽度计）
/// - assignments：方向 → macOS keyCode（如 W=up, A=left…）；缺省方向不响应
public struct JoystickBinding: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var cx: Double
    public var cy: Double
    public var radius: Double
    public var assignments: [JoystickDirection: Int]

    public init(id: UUID = UUID(),
                name: String = "摇杆",
                cx: Double = 0.15, cy: Double = 0.8, radius: Double = 0.12,
                assignments: [JoystickDirection: Int] = [:]) {
        self.id = id
        self.name = name
        self.cx = cx
        self.cy = cy
        self.radius = radius
        self.assignments = assignments
    }

    /// 默认 WASD 预置（W 上 / A 左 / S 下 / D 右）
    public static var wasdPreset: [JoystickDirection: Int] {
        [.up: 13, .left: 0, .down: 1, .right: 2]
    }
}

/// 主机侧输入源（键盘 / 鼠标 / 手柄）
public enum InputSource: Codable, Hashable, Sendable {
    /// 键盘键码（macOS keyCode）
    case keyCode(Int)
    /// 手柄按钮
    case gamepadButton(String)
    /// 手柄摇杆轴
    case gamepadAxis(pad: String, axis: String)
    /// 鼠标区域（归一化坐标，x/y 与 w/h 均为 0~1）
    case mouseRegion(x: Double, y: Double, w: Double, h: Double)
}

/// Guest 侧目标（触摸 / 按键 / 手势）
public enum TouchTarget: Codable, Hashable, Sendable {
    /// 单点触摸（屏幕归一化坐标 0~1）
    case tap(x: Double, y: Double)
    /// 滑动手势（起点到终点 + 时长毫秒）
    case swipe(x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int)
    /// 映射为 Android 键码
    case androidKey(Int)
}

/// 常用 macOS keyCode → 可读名（映射编辑器/画布标记共用）
public enum KeyNames {
    public static let byKeyCode: [Int: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 31: "O", 32: "U", 34: "I", 35: "P", 37: "L",
        38: "J", 40: "K", 45: "N", 46: "M",
        36: "Return", 49: "Space", 53: "Esc",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        58: "Option", 56: "Left Shift", 59: "Control",
    ]

    public static func label(for keyCode: Int) -> String {
        byKeyCode[keyCode] ?? "键码 \(keyCode)"
    }
}
