import Foundation
import AppKit

enum GBAImage {
    /// 把 RGBA8 帧缓冲转 PNG。帧缓冲 alpha 通道恒为 255，使用 premultipliedLast（等价于直通）。
    /// 纯函数，便于单测；不触盘。
    static func png(from frame: GBACoreFrame) -> Data? {
        let w = frame.width
        let h = frame.height
        guard w > 0, h > 0, frame.rgba.count >= w * h * 4 else { return nil }

        var result: Data?
        frame.rgba.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let space = CGColorSpaceCreateDeviceRGB()
            let binfo = CGImageAlphaInfo.premultipliedLast.rawValue
            guard let ctx = CGContext(
                data: UnsafeMutableRawPointer(mutating: base),
                width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: space, bitmapInfo: binfo
            ) else { return }
            guard let cg = ctx.makeImage() else { return }
            let rep = NSBitmapImageRep(cgImage: cg)
            result = rep.representation(using: .png, properties: [:])
        }
        return result
    }
}
