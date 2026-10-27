import CoreGraphics
import Foundation

/// 等比缩放（aspect fit）几何换算，纯函数可单测。
enum AspectFitMapper {
    /// 内容在容器内等比居中后的矩形
    static func fittedRect(content: CGSize, in bounds: CGSize) -> CGRect? {
        guard content.width > 0, content.height > 0,
              bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(bounds.width / content.width, bounds.height / content.height)
        let width = content.width * scale
        let height = content.height * scale
        return CGRect(x: (bounds.width - width) / 2,
                      y: (bounds.height - height) / 2,
                      width: width,
                      height: height)
    }

    /// 视图坐标 → guest 像素坐标；落在信箱黑边内返回 nil
    static func guestCoordinates(point: CGPoint, in bounds: CGSize, guest: CGSize) -> CGPoint? {
        guard let rect = fittedRect(content: guest, in: bounds) else { return nil }
        let x = (point.x - rect.minX) / rect.width * guest.width
        let y = (point.y - rect.minY) / rect.height * guest.height
        guard x >= 0, y >= 0, x < guest.width, y < guest.height else { return nil }
        return CGPoint(x: x, y: y)
    }
}
