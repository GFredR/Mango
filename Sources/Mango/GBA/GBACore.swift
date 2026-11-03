import Foundation

/// GBA 按键，rawValue 对齐 GBA 手柄寄存器位序（bit0=A … bit9=L），
/// 便于 `GBAInput` 直接按位拼装。
enum GBAKey: UInt8, CaseIterable {
    case a = 0
    case b = 1
    case select = 2
    case start = 3
    case right = 4
    case left = 5
    case up = 6
    case down = 7
    case r = 8
    case l = 9
}

/// 同时按下的按键集合（位掩码）。
struct GBAInput: OptionSet, Equatable {
    let rawValue: UInt16
    static let a      = GBAInput(rawValue: 0x0001)
    static let b      = GBAInput(rawValue: 0x0002)
    static let select = GBAInput(rawValue: 0x0004)
    static let start  = GBAInput(rawValue: 0x0008)
    static let right  = GBAInput(rawValue: 0x0010)
    static let left   = GBAInput(rawValue: 0x0020)
    static let up     = GBAInput(rawValue: 0x0040)
    static let down   = GBAInput(rawValue: 0x0080)
    static let r      = GBAInput(rawValue: 0x0100)
    static let l      = GBAInput(rawValue: 0x0200)
}

/// 一帧画面：RGBA8，行优先，长度 = width * height * 4。
struct GBACoreFrame: Equatable {
    let width: Int
    let height: Int
    /// RGBA8 像素数据
    let rgba: Data
}

/// GBA 模拟核心协议：渲染、输入、存档与生命周期对上层完全解耦，
/// DemoGBACore（内置演示）与 LibmgbaCore（内嵌 mGBA）都遵循它。
protocol GBACore: AnyObject {
    var title: String { get }
    var frameWidth: Int { get }
    var frameHeight: Int { get }
    /// 是否已加载可运行的 ROM（未加载时 currentFrame 返回 nil）。
    var isLoaded: Bool { get }

    /// 加载 ROM。非 .gba / 不支持格式返回 false。
    @discardableResult
    func load(rom url: URL) -> Bool
    /// 推进一帧模拟；随后 currentFrame() 给出最新画面。
    func step()
    /// 当前帧（未加载返回 nil）。
    func currentFrame() -> GBACoreFrame?
    /// 设置当前按住的按键（位掩码）。
    func setInput(_ input: GBAInput)
    /// 即时重置（不含存档）。
    func reset()

    /// 即时存档（快进/快照），返回可序列化数据。
    func saveState() -> Data
    /// 读回即时存档；失败返回 false。
    @discardableResult
    func loadState(_ data: Data) -> Bool

    /// 电池存档（SRAM，持久进度）。
    func batterySave() -> Data
    /// 注入电池存档。
    func setBatterySave(_ data: Data)
}

/// 核心工厂：优先用内嵌的 libmgba；不可用时降级到内置演示核心，
/// 保证 GBA tab 在「未嵌入 mGBA 框架」时仍可打开、可玩演示、可验证链路。
enum GBACoreFactory {
    static func make() -> GBACore {
        #if MGBA_EMBEDDED
        if let core = LibmgbaCore() { return core }
        #endif
        return DemoGBACore()
    }
}
