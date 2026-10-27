import Foundation

/// RFB 3.8 协议的纯函数与结构（可单测）。仅实现 None 认证 + Raw 编码所需子集。
enum RFB {
    static let protocolVersionString = "RFB 003.008\n"
    static let securityTypeNone: UInt8 = 1

    // MARK: - 读

    static func readU16(_ data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let start = data.startIndex + offset
        return UInt16(data[start]) << 8 | UInt16(data[start + 1])
    }

    static func readU32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let start = data.startIndex + offset
        var value: UInt32 = 0
        for i in 0..<4 {
            value = value << 8 | UInt32(data[start + i])
        }
        return value
    }

    // MARK: - 写（客户端消息）

    private static func u16BE(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt16(value).bigEndian) { Data($0) }
    }

    private static func u32BE(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    /// SetPixelFormat：请求 32bpp BGRX 小端（与 framebuffer 字节布局一致）
    /// 报文总长 20 字节 = type(1) + pad(3) + 像素格式(16)。
    /// ⚠️ 多补任何字节都会让 QEMU 把后续字节当成下一条消息的开头，协议流整体错位、画面永远黑（实机踩坑）
    static func clientSetPixelFormat() -> Data {
        var d = Data([0, 0, 0, 0])          // type 0 + pad3
        d.append(contentsOf: [32])          // bitsPerPixel (U8)
        d.append(contentsOf: [24])          // depth (U8)
        d.append(contentsOf: [0])           // bigEndian = false
        d.append(contentsOf: [1])           // trueColor
        d.append(u16BE(255))                // redMax
        d.append(u16BE(255))                // greenMax
        d.append(u16BE(255))                // blueMax
        d.append(contentsOf: [16, 8, 0])    // r/g/b shift
        d.append(contentsOf: [0, 0, 0])     // format 尾部 pad3（像素格式凑满 16 字节，到此报文结束）
        return d
    }

    static func clientSetEncodings() -> Data {
        var d = Data([2, 0])                // type 2 + pad
        d.append(u16BE(1))                  // 1 个编码
        d.append(u32BE(0))                  // Raw
        return d
    }

    static func framebufferUpdateRequest(incremental: Bool, width: Int, height: Int) -> Data {
        var d = Data([3, incremental ? 1 : 0])
        d.append(u16BE(0))
        d.append(u16BE(0))
        d.append(u16BE(width))
        d.append(u16BE(height))
        return d
    }

    static func pointerEvent(x: Int, y: Int, buttonMask: UInt8) -> Data {
        var d = Data([5, buttonMask])
        d.append(u16BE(x))
        d.append(u16BE(y))
        return d
    }

    static func keyEvent(keysym: UInt32, down: Bool) -> Data {
        var d = Data([4, down ? 1 : 0, 0, 0])
        d.append(u32BE(keysym))
        return d
    }

    // MARK: - 读（服务器消息）

    struct ServerInit: Equatable {
        var width: Int
        var height: Int
        var name: String
    }

    static func parseServerInit(_ data: Data, at offset: Int) -> (ServerInit, Int)? {
        guard let w = readU16(data, at: offset),
              let h = readU16(data, at: offset + 2),
              let nameLength = readU32(data, at: offset + 20) else { return nil }
        let total = 24 + Int(nameLength)
        guard data.count - (data.startIndex + offset) >= total else { return nil }
        let nameStart = data.startIndex + offset + 24
        let name = String(data: data.subdata(in: nameStart..<(nameStart + Int(nameLength))),
                          encoding: .utf8) ?? ""
        return (ServerInit(width: Int(w), height: Int(h), name: name), total)
    }

    struct RectHeader: Equatable {
        var x: Int
        var y: Int
        var w: Int
        var h: Int
        var encoding: UInt32
    }

    static func parseRectHeader(_ data: Data, at offset: Int) -> (RectHeader, Int)? {
        guard let x = readU16(data, at: offset),
              let y = readU16(data, at: offset + 2),
              let w = readU16(data, at: offset + 4),
              let h = readU16(data, at: offset + 6),
              let encoding = readU32(data, at: offset + 8) else { return nil }
        return (RectHeader(x: Int(x), y: Int(y), w: Int(w), h: Int(h), encoding: encoding), 12)
    }
}
