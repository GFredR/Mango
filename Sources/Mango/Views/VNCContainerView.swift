import AppKit
import SwiftUI

/// 把 VNC 画面内嵌进 SwiftUI 画布，并承接鼠标/键盘输入
struct VNCContainerView: NSViewRepresentable {
    let client: VNCClient

    func makeNSView(context: Context) -> VNCScreenView {
        let view = VNCScreenView()
        view.attach(client: client)
        return view
    }

    func updateNSView(_ nsView: VNCScreenView, context: Context) {
        nsView.attachIfNeeded(client: client)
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
        guard let fitted = AspectFitMapper.fittedRect(
            content: CGSize(width: image.width, height: image.height),
            in: bounds.size
        ) else { return }
        context.draw(image, in: fitted)
    }

    // MARK: 输入 → VNC（NSView 原点在左下，guest 原点在左上）

    private func guestPoint(from event: NSEvent) -> (x: Int, y: Int)? {
        let location = convert(event.locationInWindow, from: nil)
        let flipped = CGPoint(x: location.x, y: bounds.height - location.y)
        guard let point = AspectFitMapper.guestCoordinates(point: flipped,
                                                           in: bounds.size,
                                                           guest: guestSize) else { return nil }
        return (Int(point.x), Int(point.y))
    }

    private func sendPointer(event: NSEvent, buttonMask: UInt8) {
        guard let guest = guestPoint(from: event) else { return }
        client?.sendPointer(x: guest.x, y: guest.y, buttonMask: buttonMask)
    }

    override func mouseDown(with event: NSEvent) { sendPointer(event: event, buttonMask: 1) }
    override func mouseDragged(with event: NSEvent) { sendPointer(event: event, buttonMask: 1) }
    override func mouseUp(with event: NSEvent) { sendPointer(event: event, buttonMask: 0) }
    override func rightMouseDown(with event: NSEvent) { sendPointer(event: event, buttonMask: 4) }
    override func rightMouseUp(with event: NSEvent) { sendPointer(event: event, buttonMask: 0) }
    override func otherMouseDown(with event: NSEvent) { sendPointer(event: event, buttonMask: 2) }
    override func otherMouseUp(with event: NSEvent) { sendPointer(event: event, buttonMask: 0) }

    override func keyDown(with event: NSEvent) {
        guard let keysym = KeysymMap.keysym(keyCode: event.keyCode,
                                            characters: event.charactersIgnoringModifiers) else { return }
        client?.sendKey(keysym: keysym, down: true)
    }

    override func keyUp(with event: NSEvent) {
        guard let keysym = KeysymMap.keysym(keyCode: event.keyCode,
                                            characters: event.charactersIgnoringModifiers) else { return }
        client?.sendKey(keysym: keysym, down: false)
    }
}
