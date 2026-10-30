import Foundation

/// 摇杆方向合成：纯函数，便于单测。
/// 屏幕坐标系 y 向下为正，故「上」= 负 y。
enum JoystickMath: Sendable {
    /// 方向 → 单位向量
    static let unitVectors: [JoystickDirection: (x: Double, y: Double)] = [
        .up: (0, -1), .down: (0, 1), .left: (-1, 0), .right: (1, 0)
    ]

    /// 由当前按住的键集合 + 赋值表，求出激活方向集合
    static func activeDirections(heldKeys: Set<Int>,
                                assignments: [JoystickDirection: Int]) -> Set<JoystickDirection> {
        var result: Set<JoystickDirection> = []
        for (dir, code) in assignments where heldKeys.contains(code) {
            result.insert(dir)
        }
        return result
    }

    /// 由激活方向合成归一化方向向量（单位圆内）：
    /// 多方向相加后归一化（W+D → 右上，模长 1）；无激活方向返回 nil。
    static func resultant(_ directions: Set<JoystickDirection>) -> (x: Double, y: Double)? {
        guard !directions.isEmpty else { return nil }
        var x = 0.0, y = 0.0
        for d in directions {
            if let v = unitVectors[d] {
                x += v.x
                y += v.y
            }
        }
        let mag = sqrt(x * x + y * y)
        guard mag > 0 else { return nil }
        return (x / mag, y / mag)
    }
}

/// 键位映射运行时（M3.5，提前自 M7）。
/// 接管键盘 keyDown/keyUp，按激活档案路由：
/// - tap：按下即点一下（down+up）
/// - swipe：按下触发一次性插值滑动
/// - joystick：方向键按住期间持续偏移（down 在中心→移动保持→松开抬起）
/// 只经 QMP 注入（Bliss 模板通道），与既有 tap 一致；非模板路径 sendPointer 为 nil 即不消费。
@MainActor
final class KeyMappingController: ObservableObject {
    /// 注入通道：归一化坐标 + down?(nil=移动)。nil = 不可注入（非 Bliss/未连）
    var sendPointer: ((Double, Double, Bool?) -> Void)?

    private(set) var tapSwipeBindings: [Binding] = []
    private(set) var joystickBindings: [JoystickBinding] = []

    private var heldKeys = Set<Int>()
    private var joystickDown: [UUID: Bool] = [:]
    /// 给画布可视化的当前方向（归一化单位向量），nil=回中
    @Published private(set) var joystickVectors: [UUID: (x: Double, y: Double)] = [:]

    /// 切换档案：先抬起旧摇杆指针，清状态，再载入新绑定
    func setProfile(bindings: [Binding], joysticks: [JoystickBinding]) {
        liftAll()
        tapSwipeBindings = bindings
        joystickBindings = joysticks
    }

    /// 停 VM / 断开：抬起所有摇杆指针，清空按住状态
    func reset() {
        liftAll()
    }

    private func liftAll() {
        for jb in joystickBindings where joystickDown[jb.id] == true {
            sendPointer?(jb.cx, jb.cy, false)
            joystickDown[jb.id] = false
        }
        heldKeys.removeAll()
        joystickVectors.removeAll()
    }

    // MARK: - 键盘事件路由

    /// 返回 true = 事件已被映射消费（不应再转发 guest keysym）
    func handleKeyDown(_ code: Int) -> Bool {
        if let binding = tapSwipeBindings.first(where: { matches($0.source, code) }) {
            switch binding.target {
            case .tap(let x, let y):
                sendTap(x: x, y: y)
                return true
            case .swipe(let x1, let y1, let x2, let y2, let durationMs):
                performSwipe(x1: x1, y1: y1, x2: x2, y2: y2, durationMs: durationMs)
                return true
            case .androidKey:
                return false  // 暂未接
            }
        }
        if isJoystickDirectionKey(code) {
            heldKeys.insert(code)
            recomputeJoysticks()
            return true
        }
        return false
    }

    /// 返回 true = 事件被映射消费
    func handleKeyUp(_ code: Int) -> Bool {
        if heldKeys.contains(code) {
            heldKeys.remove(code)
            recomputeJoysticks()
            return true
        }
        return false
    }

    private func matches(_ source: InputSource, _ code: Int) -> Bool {
        if case .keyCode(let c) = source { return c == code }
        return false
    }

    private func isJoystickDirectionKey(_ code: Int) -> Bool {
        joystickBindings.contains { $0.assignments.values.contains(code) }
    }

    // MARK: - tap / swipe

    private func sendTap(x: Double, y: Double) {
        sendPointer?(x, y, true)
        sendPointer?(x, y, false)
    }

    private func performSwipe(x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int) {
        let send = sendPointer
        send?(x1, y1, true)
        let steps = max(2, max(1, durationMs) / 16)
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let nx = x1 + (x2 - x1) * t
            let ny = y1 + (y2 - y1) * t
            let delay = Double(i) * Double(durationMs) / 1000.0 / Double(steps)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [send] in
                send?(nx, ny, nil)
            }
        }
        let total = Double(durationMs) / 1000.0
        DispatchQueue.main.asyncAfter(deadline: .now() + total) { [send] in
            send?(x2, y2, false)
        }
    }

    // MARK: - joystick

    private func recomputeJoysticks() {
        for jb in joystickBindings {
            let dirs = JoystickMath.activeDirections(heldKeys: heldKeys, assignments: jb.assignments)
            guard let vec = JoystickMath.resultant(dirs) else {
                if joystickDown[jb.id] == true {
                    sendPointer?(jb.cx, jb.cy, false)
                    joystickDown[jb.id] = false
                }
                joystickVectors[jb.id] = nil
                continue
            }
            if joystickDown[jb.id] != true {
                sendPointer?(jb.cx, jb.cy, true)  // begin 在中心
                joystickDown[jb.id] = true
            }
            let px = jb.cx + vec.x * jb.radius
            let py = jb.cy + vec.y * jb.radius
            sendPointer?(px, py, nil)  // 移动（保持）
            joystickVectors[jb.id] = vec
        }
    }
}
