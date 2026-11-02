import SwiftUI

/// 画布上的摇杆可视化：圆环 + 当前方向指示线。
/// 坐标与注入一致：屏幕 x = geo.width * 归一化X，y = geo.height * 归一化Y，
/// 因此环的横向半径 = radius*geo.width、纵向半径 = radius*geo.height（略呈椭圆）。
struct JoystickOverlay: View {
    let binding: JoystickBinding
    let vector: (x: Double, y: Double)?
    let geometry: GeometryProxy

    var body: some View {
        let cx = geometry.size.width * CGFloat(binding.cx)
        let cy = geometry.size.height * CGFloat(binding.cy)
        let rx = geometry.size.width * CGFloat(binding.radius)
        let ry = geometry.size.height * CGFloat(binding.radius)

        return ZStack {
            Path { p in
                p.addEllipse(in: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
            }
            .stroke(Color.cyan, lineWidth: 2)

            if let v = vector {
                let ex = cx + CGFloat(v.x) * rx
                let ey = cy + CGFloat(v.y) * ry
                Path { p in
                    p.move(to: CGPoint(x: cx, y: cy))
                    p.addLine(to: CGPoint(x: ex, y: ey))
                }
                .stroke(Color.cyan, lineWidth: 3)
            }

            Circle()
                .fill(Color.cyan)
                .frame(width: 8, height: 8)
                .position(x: cx, y: cy)
        }
        .opacity(vector != nil ? 1.0 : 0.35)
        .allowsHitTesting(false)
    }
}
