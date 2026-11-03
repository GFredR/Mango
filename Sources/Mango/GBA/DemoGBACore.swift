import Foundation

/// 内置演示核心（零依赖，纯 Swift）。
/// 不是真 GBA——生成一张会动的测试图 + 一个可被按键移动的小方块，
/// 用于在无 mGBA 框架时让 GBA tab 仍可打开、可交互、可验证「选 ROM → 运行 → 渲染 → 输入 → 存读档」整条链路。
/// 当 `MGBA_EMBEDDED` 生效且 libmgba 可用时，工厂会改返回 LibmgbaCore，本类退为降级兜底。
final class DemoGBACore: GBACore {
    let frameWidth = 240
    let frameHeight = 160
    private(set) var title = "演示核心（未嵌入 mGBA）"
    private(set) var isLoaded = false

    private var frameIndex = 0
    private var inputMask: UInt16 = 0
    private var spriteX = 112  // 16x16 方块，居中
    private var spriteY = 72

    // MARK: - 加载

    @discardableResult
    func load(rom url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "gba" else { return false }
        title = url.deletingPathExtension().lastPathComponent
        isLoaded = true
        reset()
        return true
    }

    func reset() {
        frameIndex = 0
        spriteX = 112
        spriteY = 72
    }

    // MARK: - 帧推进

    func step() {
        guard isLoaded else { return }
        frameIndex &+= 1
        let step = 2
        if held(.up)    { spriteY = max(0, spriteY - step) }
        if held(.down)  { spriteY = min(frameHeight - 16, spriteY + step) }
        if held(.left)  { spriteX = max(0, spriteX - step) }
        if held(.right) { spriteX = min(frameWidth - 16, spriteX + step) }
    }

    private func held(_ key: GBAKey) -> Bool {
        inputMask & (UInt16(1) << key.rawValue) != 0
    }

    func setInput(_ input: GBAInput) {
        inputMask = input.rawValue
    }

    // MARK: - 帧缓冲（RGBA8）

    func currentFrame() -> GBACoreFrame? {
        guard isLoaded else { return nil }
        var buf = Data(count: frameWidth * frameHeight * 4)
        buf.withUnsafeMutableBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            // 背景：随时间滚动的竖条彩条（每帧位移，便于肉眼/测试察觉动画）
            let hue = frameIndex % frameWidth
            for y in 0..<frameHeight {
                for x in 0..<frameWidth {
                    let i = (y * frameWidth + x) * 4
                    let shift = (x + hue) % frameWidth
                    base[i + 0] = UInt8((shift * 255) / frameWidth)
                    base[i + 1] = UInt8((((frameWidth - shift) * 255) / frameWidth))
                    base[i + 2] = UInt8((y * 255) / frameHeight)
                    base[i + 3] = 255
                }
            }
            // 方块：白色描边 + 红心，位置随方向键移动
            let pressedA = inputMask & (1 << GBAKey.a.rawValue) != 0
            let fill: (UInt8, UInt8, UInt8) = pressedA ? (255, 80, 80) : (245, 245, 245)
            for dy in 0..<16 {
                for dx in 0..<16 {
                    let px = spriteX + dx, py = spriteY + dy
                    guard px >= 0, py >= 0, px < frameWidth, py < frameHeight else { continue }
                    let edge = dx == 0 || dx == 15 || dy == 0 || dy == 15
                    let (r, g, b) = edge ? (245, 245, 245) : fill
                    let i = (py * frameWidth + px) * 4
                    base[i + 0] = r; base[i + 1] = g; base[i + 2] = b; base[i + 3] = 255
                }
            }
        }
        return GBACoreFrame(width: frameWidth, height: frameHeight, rgba: buf)
    }

    // MARK: - 存档

    func saveState() -> Data {
        var d = Data()
        d.append(UInt8((frameIndex >> 24) & 0xFF))
        d.append(UInt8((frameIndex >> 16) & 0xFF))
        d.append(UInt8((frameIndex >> 8) & 0xFF))
        d.append(UInt8(frameIndex & 0xFF))
        d.append(UInt8((spriteX >> 8) & 0xFF))
        d.append(UInt8(spriteX & 0xFF))
        d.append(UInt8((spriteY >> 8) & 0xFF))
        d.append(UInt8(spriteY & 0xFF))
        d.append(UInt8((inputMask >> 8) & 0xFF))
        d.append(UInt8(inputMask & 0xFF))
        return d
    }

    func loadState(_ data: Data) -> Bool {
        guard data.count >= 10 else { return false }
        let fi = UInt32(data[0]) << 24 | UInt32(data[1]) << 16 | UInt32(data[2]) << 8 | UInt32(data[3])
        let sx = UInt16(data[4]) << 8 | UInt16(data[5])
        let sy = UInt16(data[6]) << 8 | UInt16(data[7])
        let im = UInt16(data[8]) << 8 | UInt16(data[9])
        frameIndex = Int(fi)
        spriteX = Int(sx)
        spriteY = Int(sy)
        inputMask = im
        return true
    }

    func batterySave() -> Data { saveState() }
    func setBatterySave(_ data: Data) { _ = loadState(data) }

    // MARK: - 测试诊断（@testable 可见）

    var diagnostic: (frameIndex: Int, x: Int, y: Int) {
        (frameIndex, spriteX, spriteY)
    }
}
