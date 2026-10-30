import AppKit
import SwiftUI

/// 把 VNC 画面内嵌进 SwiftUI 画布，并承接鼠标/键盘输入
struct VNCContainerView: NSViewRepresentable {
    let client: VNCClient
    /// 竖屏模式：guest 用 wm size 768x1024 做逻辑分辨率覆盖，
    /// framebuffer 仍是 1024x768，信箱区外的左右杆区是 SurfaceFlinger
    /// 永远不会重绘的死像素（残留横屏时代的旧画面）。客户端直接盖黑。
    var isPortrait: Bool = false
    /// 全屏铺满（拉伸去黑边），见 VNCScreenView.stretchToFill
    var stretchToFill: Bool = false
    /// 键位映射拦截（M3），见 VNCScreenView.externalKeyDown
    var externalKeyDown: ((NSEvent) -> Bool)? = nil
    /// 键位映射 keyUp 拦截（M3.5 摇杆：方向键松开需收回），见 VNCScreenView.externalKeyUp
    var externalKeyUp: ((NSEvent) -> Bool)? = nil
    /// 取点模式回调（键位映射编辑器），见 VNCScreenView.onGuestTap
    var onGuestTap: ((Double, Double) -> Void)? = nil

    func makeNSView(context: Context) -> VNCScreenView {
        let view = VNCScreenView()
        view.attach(client: client)
        view.isPortrait = isPortrait
        view.stretchToFill = stretchToFill
        view.externalKeyDown = externalKeyDown
        view.externalKeyUp = externalKeyUp
        view.onGuestTap = onGuestTap
        return view
    }

    func updateNSView(_ nsView: VNCScreenView, context: Context) {
        nsView.attachIfNeeded(client: client)
        nsView.isPortrait = isPortrait
        nsView.stretchToFill = stretchToFill
        nsView.externalKeyDown = externalKeyDown
        nsView.externalKeyUp = externalKeyUp
        nsView.onGuestTap = onGuestTap
    }
}

final class VNCScreenView: NSView {
    private var client: VNCClient?
    private var guestSize: CGSize = .zero {
        didSet { needsDisplay = true }
    }
    private var lastImage: CGImage? {
        didSet { needsDisplay = true }
    }
    /// 竖屏模式下盖黑信箱区外的死像素（由 SwiftUI 侧传入）
    var isPortrait: Bool = false {
        didSet { needsDisplay = true }
    }
    /// 键位映射拦截：返回 true = 事件已被映射消费（不转发 guest keysym）
    var externalKeyDown: ((NSEvent) -> Bool)?
    /// 键位映射 keyUp 拦截（M3.5 摇杆）：返回 true = 已被映射消费
    var externalKeyUp: ((NSEvent) -> Bool)?
    /// 取点模式回调（键位映射编辑器）：非 nil 时 mouseDown 返回 guest 归一化坐标
    /// 并消费事件（不注入触摸）
    var onGuestTap: ((Double, Double) -> Void)?
    /// 全屏铺满：忽略宽高比拉伸 guest 画面占满视图（去黑边）。
    /// 仅横屏生效；纯客户端绘制/映射变化，不触碰 VM 状态，退出全屏零风险。
    var stretchToFill: Bool = false {
        didSet { needsDisplay = true }
    }

    override var acceptsFirstResponder: Bool { true }

    func attach(client: VNCClient) {
        guard self.client !== client else { return }
        self.client = client
        client.onFrame = { [weak self] image in
            self?.lastImage = image
        }
        client.onReady = { [weak self] width, height in
            guard let self else { return }
            self.guestSize = CGSize(width: width, height: height)
            TouchTrace.log("视图就绪 guestSize=\(width)x\(height)")
            self.window?.makeFirstResponder(self)
        }
        // 首帧竞态兜底：缓存帧立即补投 + 强制服务器全帧重发
        client.replayAndRefresh()
        // 保留 EmulatorView 已挂的 onError 日志钩子，不覆盖
        let previous = client.onError
        client.onError = { message in
            previous?(message)
            NSLog("Mango VNC: %@", message)
        }
        needsDisplay = true
    }

    func attachIfNeeded(client: VNCClient) {
        attach(client: client)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(bounds)
        guard let image = lastImage else { return }
        // 铺满模式：直接占满视图（宽高分别缩放，轻微变形换无黑边）
        if stretchToFill, !isPortrait {
            context.draw(image, in: bounds)
            return
        }
        guard let fitted = AspectFitMapper.fittedRect(
            content: CGSize(width: image.width, height: image.height),
            in: bounds.size
        ) else { return }
        context.draw(image, in: fitted)
        if isPortrait {
            overlayPortraitDeadBars(context: context, fitted: fitted)
        }
    }

    /// 竖屏时 framebuffer 信箱区外的左右杆区是死像素（SurfaceFlinger 只重绘
    /// physicalFrame [224..800]，杆区残留切换前的横屏画面）。客户端盖黑。
    /// 杆宽按 guest 像素推算：逻辑 768x1024 以高度撑满 fb（宽 768*0.75=576），
    /// 左右各留 (1024-576)/2 = 224。
    private func overlayPortraitDeadBars(context: CGContext, fitted: CGRect) {
        let guestW = guestSize.width, guestH = guestSize.height
        guard guestW > guestH else { return }  // 只在 guest 逻辑竖屏时成立
        let contentWidth = guestH * 0.75
        let inset = (guestW - contentWidth) / 2
        guard inset > 1 else { return }
        let scale = fitted.width / guestW
        let barWidth = inset * scale
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: fitted.minX, y: fitted.minY,
                            width: barWidth, height: fitted.height))
        context.fill(CGRect(x: fitted.maxX - barWidth, y: fitted.minY,
                            width: barWidth, height: fitted.height))
    }

    // MARK: 输入 → VNC（NSView 原点在左下，guest 原点在左上）

    private func guestPoint(from event: NSEvent) -> (x: Int, y: Int)? {
        let location = convert(event.locationInWindow, from: nil)
        let flipped = CGPoint(x: location.x, y: bounds.height - location.y)
        // 铺满模式：视图与 guest 线性映射（无 letterbox 偏移）
        if stretchToFill, !isPortrait, guestSize.width > 0, guestSize.height > 0 {
            return (Int(flipped.x * guestSize.width / bounds.width),
                    Int(flipped.y * guestSize.height / bounds.height))
        }
        guard let point = AspectFitMapper.guestCoordinates(point: flipped,
                                                           in: bounds.size,
                                                           guest: guestSize) else { return nil }
        return (Int(point.x), Int(point.y))
    }

    private func sendPointer(event: NSEvent, buttonMask: UInt8) {
        let location = convert(event.locationInWindow, from: nil)
        let flipped = CGPoint(x: location.x, y: bounds.height - location.y)
        // 取点模式：回调归一化坐标并消费，不注入触摸
        if let picker = onGuestTap, guestSize.width > 0, buttonMask == 1 {
            let nx = max(0, min(1, flipped.x / bounds.width))
            let ny = max(0, min(1, flipped.y / bounds.height))
            picker(Double(nx), Double(ny))
            return
        }
        guard let guest = guestPoint(from: event) else {
            // 坐标映射失败（典型：guestSize 还没生效）→ 静默丢弃，必须留痕
            TouchTrace.log("视图层丢弃：guestPoint 映射失败 bounds=\(bounds.size) guestSize=\(guestSize)")
            return
        }
        client?.sendPointer(x: guest.x, y: guest.y, buttonMask: buttonMask)
    }

    override func mouseDown(with event: NSEvent) { touchTraceRaw(event, "down"); sendPointer(event: event, buttonMask: 1) }
    override func mouseDragged(with event: NSEvent) { sendPointer(event: event, buttonMask: 1) }
    override func mouseUp(with event: NSEvent) { touchTraceRaw(event, "up"); sendPointer(event: event, buttonMask: 0) }

    /// 视图层收到原始鼠标事件的留痕：与拦截器日志对照，
    /// 若只有这行没有拦截器行 = 事件死在映射/发送段；这行都没有 = 事件没进视图
    private func touchTraceRaw(_ event: NSEvent, _ name: String) {
        let loc = convert(event.locationInWindow, from: nil)
        TouchTrace.log("view raw \(name) window=\(loc) bounds=\(bounds.size) firstResponder=\(window?.firstResponder === self)")
    }
    override func rightMouseDown(with event: NSEvent) { sendPointer(event: event, buttonMask: 4) }
    override func rightMouseUp(with event: NSEvent) { sendPointer(event: event, buttonMask: 0) }
    override func otherMouseDown(with event: NSEvent) { sendPointer(event: event, buttonMask: 2) }
    override func otherMouseUp(with event: NSEvent) { sendPointer(event: event, buttonMask: 0) }

    override func keyDown(with event: NSEvent) {
        // 键位映射优先：命中绑定则由映射消费（注入触摸），不转发 keysym
        if let handler = externalKeyDown, handler(event) { return }
        // 全屏时 Esc 必须留给系统退出全屏，绝不发给 guest——
        // 控制条已隐藏，Esc 是唯一键盘退出通道（防"退不出全屏"，用户红线）
        if event.keyCode == 53, window?.styleMask.contains(.fullScreen) == true {
            super.keyDown(with: event)
            return
        }
        guard let keysym = KeysymMap.keysym(keyCode: event.keyCode,
                                            characters: event.charactersIgnoringModifiers) else { return }
        client?.sendKey(keysym: keysym, down: true)
    }

    override func keyUp(with event: NSEvent) {
        if let handler = externalKeyUp, handler(event) { return }
        guard let keysym = KeysymMap.keysym(keyCode: event.keyCode,
                                            characters: event.charactersIgnoringModifiers) else { return }
        client?.sendKey(keysym: keysym, down: false)
    }
}
