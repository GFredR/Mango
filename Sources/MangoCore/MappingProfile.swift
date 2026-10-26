import Foundation

/// 键位映射档案：一组「输入源 → 屏幕目标」绑定，可绑定到特定包名。
/// M3 由映射编辑器读写、经 InputBridge 下发到 Guest。
public struct MappingProfile: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// 可选：绑定到某个 App 包名，为空则为全局默认
    public var packageBound: String?
    public var bindings: [Binding]

    public init(id: UUID = UUID(),
                name: String,
                packageBound: String? = nil,
                bindings: [Binding] = []) {
        self.id = id
        self.name = name
        self.packageBound = packageBound
        self.bindings = bindings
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
    /// 摇杆：屏幕上的圆形区域，输出连续方向
    case joystick(cx: Double, cy: Double, radius: Double)
}
