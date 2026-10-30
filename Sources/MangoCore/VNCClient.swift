import CoreGraphics
import Foundation
import Network

/// 极简 RFB/VNC 客户端：None 认证 + Raw 编码，面向 localhost 内嵌画面。
/// 网络 IO 与解析在自串行队列；回调统一回主线程。
final class VNCClient {
    /// 收到新帧（主线程）
    var onFrame: ((CGImage) -> Void)?
    /// 握手完成，知道分辨率（主线程）
    var onReady: ((Int, Int) -> Void)?
    var onError: ((String) -> Void)?

    /// 输出帧率回调（主线程）：每秒推送一次最近 1s 内收到的帧数。
    /// VNC 为增量更新，画面静止时不送帧，故静止时 FPS 自然偏低——反映真实输出帧率。
    var onFrameRate: ((Double) -> Void)?

    // MARK: 帧率统计（滑动窗口：最近 1s 内 onFrame 次数）
    private var frameTimestamps: [CFAbsoluteTime] = []
    private var lastFpsReport: CFAbsoluteTime = 0

    /// 纯函数：统计 [now-window, now] 窗口内的帧数（可单测）。
    nonisolated static func fps(in timestamps: [CFAbsoluteTime],
                               window: CFAbsoluteTime = 1.0,
                               now: CFAbsoluteTime) -> Int {
        timestamps.filter { now - $0 <= window }.count
    }

    private let queue = DispatchQueue(label: "mango.vnc.client")
    private var connection: NWConnection?
    /// 收包缓冲。⚠️ Data 的 removeFirst 不重定基（startIndex 保留原偏移），
    /// 直接混用 subdata/下标的绝对索引会越界崩溃（实机踩坑）——
    /// 所有消费必须走 consume()，消费后显式归零 startIndex。
    var buffer = Data()

    /// QEMU 刚启动时 VNC 端口可能还没就绪，连接被拒要退避重试
    private var port: UInt16 = 0
    private var attemptsRemaining = 0
    private var active = false
    private static let retryIntervalNanos: UInt64 = 500_000_000

    /// 诊断日志钩子（主线程回调）；接入 App 日志面板排查连接层问题
    var debugLog: ((String) -> Void)?
    private func vlog(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.debugLog?(message) }
    }

    enum Phase { case version, securityTypes, securityResult, serverInit, updates }
    var phase: Phase = .version

    private var width = 0
    private var height = 0
    private var framebuffer: [UInt8] = []
    private var rectsRemaining = 0
    private var currentRect: RFB.RectHeader?
    /// 最近一帧缓存（client 队列写）。首帧可能跑赢视图挂载（onFrame 还是 nil），
    /// 没有缓存 + 静止画面不重发 = 永远黑屏（实机踩坑）
    private(set) var cachedFrame: CGImage?

    // MARK: - 生命周期

    func connect(port: UInt16, retries: Int = 10) {
        vlog("connect(port: \(port)) 被调用")
        // ⚠️ 强捕获 self（不用 [weak self]）：一次性闭包执行完即释放；曾出现
        // 「闭包执行时客户端已被释放 → guard 静默退出 → 零连接零报错」的竞态
        queue.async {
            self.resetState()
            self.port = port
            self.attemptsRemaining = retries
            self.active = true
            self.attempt()
        }
    }

    private func attempt() {
        guard active else { return }
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            fail("非法 VNC 端口 \(port)")
            return
        }
        let connection = NWConnection(host: NWEndpoint.Host("127.0.0.1"),
                                      port: endpointPort,
                                      using: NWParameters.tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .setup:
                break
            case .preparing:
                self.vlog("连接准备中…")
            case .ready:
                self.vlog("已连接，开始 RFB 握手")
                self.receiveLoop()
            case .waiting(let error):
                // ⚠️ Network.framework 的 ECONNREFUSED 常表现为 waiting 而非 failed，
                // 不处理就永远静默卡死（实机踩坑）
                self.vlog("连接等待中（服务端可能未就绪）：\(error)")
            case .failed(let error):
                if self.attemptsRemaining > 0 {
                    self.attemptsRemaining -= 1
                    self.vlog("连接失败，\(self.attemptsRemaining) 次重试剩余：\(error)")
                    self.connection = nil
                    self.queue.asyncAfter(deadline: .now() + Double(Self.retryIntervalNanos) / 1_000_000_000) { [weak self] in
                        self?.attempt()
                    }
                } else {
                    self.fail("VNC 连接失败：\(error)")
                }
            case .cancelled:
                break
            @unknown default:
                break
            }
        }
        connection.start(queue: self.queue)
    }

    func disconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            self.active = false
            self.attemptsRemaining = 0
            self.connection?.cancel()
            self.connection = nil
            self.resetState()
        }
    }

    private func resetState() {
        buffer.removeAll()
        phase = .version
        width = 0
        height = 0
        framebuffer = []
        rectsRemaining = 0
        currentRect = nil
        cachedFrame = nil
        frameTimestamps.removeAll()
        lastFpsReport = 0
    }

    private func fail(_ message: String) {
        connection?.cancel()
        DispatchQueue.main.async { [weak self] in self?.onError?(message) }
    }

    // MARK: - 收包

    private func receiveLoop() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.processBuffer()
            }
            if error == nil && !isComplete {
                self.receiveLoop()
            } else {
                self.fail("VNC 连接断开")
            }
        }
    }

    /// 消费缓冲区前 n 字节并重定基（Data 切片索引陷阱的统一收口，可单测）
    func consume(_ n: Int) {
        buffer.removeFirst(n)
        if buffer.startIndex != 0 {
            buffer = Data(buffer)
        }
    }

    func processBuffer() {
        while true {
            switch phase {
            case .version:
                guard buffer.count >= 12 else { return }
                let header = String(data: Data(buffer.prefix(12)), encoding: .ascii) ?? ""
                guard header.hasPrefix("RFB 003.") else { return fail("非 RFB 协议服务") }
                consume(12)
                sendRaw(Data(RFB.protocolVersionString.utf8))
                phase = .securityTypes

            case .securityTypes:
                guard let count = buffer.first, count > 0, buffer.count >= 1 + Int(count) else { return }
                let types = buffer.subdata(in: 1..<(1 + Int(count)))
                guard types.contains(RFB.securityTypeNone) else { return fail("服务器不支持 None 认证") }
                consume(1 + Int(count))
                sendRaw(Data([RFB.securityTypeNone]))
                phase = .securityResult

            case .securityResult:
                guard let result = RFB.readU32(buffer, at: 0) else { return }
                guard result == 0 else { return fail("VNC 认证失败") }
                consume(4)
                sendRaw(Data([1])) // ClientInit: shared = true
                phase = .serverInit

            case .serverInit:
                guard let (info, consumed) = RFB.parseServerInit(buffer, at: 0) else { return }
                consume(consumed)
                guard info.width > 0, info.height > 0,
                      info.width <= 8192, info.height <= 8192 else {
                    return fail("非法分辨率 \(info.width)x\(info.height)")
                }
                width = info.width
                height = info.height
                framebuffer = [UInt8](repeating: 0, count: width * height * 4)
                sendRaw(RFB.clientSetPixelFormat())
                sendRaw(RFB.clientSetEncodings())
                sendRaw(RFB.framebufferUpdateRequest(incremental: false, width: width, height: height))
                phase = .updates
                let w = width
                let h = height
                vlog("握手完成，分辨率 \(w)x\(h)，进入帧循环")
                DispatchQueue.main.async { [weak self] in self?.onReady?(w, h) }

            case .updates:
                guard processUpdateMessages() else { return }
            }
        }
    }

    /// true = 消化了一条完整消息，可继续循环；false = 数据不足或终止
    private func processUpdateMessages() -> Bool {
        if let header = currentRect {
            switch consumeRectData(header) {
            case .needMore:
                return false
            case .done:
                currentRect = nil
                rectsRemaining -= 1
                if rectsRemaining == 0 {
                    renderAndRequest()
                }
                return true
            }
        }
        // 还有矩形未收，但矩形头尚未解析（⚠️ 此前漏了这一步：矩形头字节被当成
        // 下一条消息重新解释，首矩形 x 高字节恰为 0 又被当作 nrect=0 的 update，
        // 导致渲染全零黑帧——实机踩坑）
        if rectsRemaining > 0 {
            guard let (rect, _) = RFB.parseRectHeader(buffer, at: 0) else { return false }
            consume(12)
            currentRect = rect
            return processUpdateMessages()
        }
        guard let type = buffer.first else { return false }
        switch type {
        case 0: // FramebufferUpdate
            guard buffer.count >= 4, let count = RFB.readU16(buffer, at: 2) else { return false }
            consume(4)
            rectsRemaining = Int(count)
            if rectsRemaining == 0 {
                renderAndRequest()
            }
            return true
        case 1: // SetColorMapEntries（我们请求 trueColor，理论上不会来；按规范跳过）
            guard buffer.count >= 6, let colours = RFB.readU16(buffer, at: 4) else { return false }
            let total = 6 + Int(colours) * 6
            guard buffer.count >= total else { return false }
            consume(total)
            return true
        case 2: // Bell
            consume(1)
            return true
        case 3: // ServerCutText
            guard buffer.count >= 8, let length = RFB.readU32(buffer, at: 4) else { return false }
            let total = 8 + Int(length)
            guard buffer.count >= total else { return false }
            consume(total)
            return true
        default:
            fail("未知消息类型 \(type)")
            return false
        }
    }

    private enum RectResult { case needMore, done }

    private func consumeRectData(_ header: RFB.RectHeader) -> RectResult {
        guard header.encoding == 0 else {
            fail("收到非 Raw 编码（\(header.encoding)），本客户端仅支持 Raw")
            return .needMore
        }
        let bytesNeeded = header.w * header.h * 4
        guard buffer.count >= bytesNeeded else { return .needMore }
        let source = buffer
        source.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            framebuffer.withUnsafeMutableBytes { destination in
                guard let destinationBase = destination.baseAddress else { return }
                for row in 0..<header.h {
                    let destinationOffset = ((header.y + row) * width + header.x) * 4
                    let sourceOffset = row * header.w * 4
                    memcpy(destinationBase + destinationOffset, base + sourceOffset, header.w * 4)
                }
            }
        }
        consume(bytesNeeded)
        return .done
    }

    private func renderAndRequest() {
        if let image = Self.makeImage(from: framebuffer, width: width, height: height) {
            if cachedFrame == nil {
                vlog("首帧已渲染 \(image.width)x\(image.height)")
            }
            cachedFrame = image
            let now = CFAbsoluteTimeGetCurrent()
            frameTimestamps.append(now)
            frameTimestamps.removeAll { now - $0 > 1.0 }
            if now - lastFpsReport >= 1.0 {
                lastFpsReport = now
                let fpsValue = Double(frameTimestamps.count)
                DispatchQueue.main.async { [weak self] in self?.onFrameRate?(fpsValue) }
            }
            DispatchQueue.main.async { [weak self] in self?.onFrame?(image) }
        }
        sendRaw(RFB.framebufferUpdateRequest(incremental: true, width: width, height: height))
    }

    /// 视图挂载较晚时调用：立即补投缓存帧，并强制服务器重发全帧。
    /// 解决竞态：首帧先于 onFrame 挂载到达被丢弃，静止画面再也不来增量更新 → 黑屏。
    func replayAndRefresh() {
        queue.async { [weak self] in
            guard let self else { return }
            if let frame = self.cachedFrame {
                DispatchQueue.main.async { [weak self] in self?.onFrame?(frame) }
            }
            if self.phase == .updates, self.width > 0, self.height > 0 {
                self.sendRaw(RFB.framebufferUpdateRequest(incremental: false,
                                                          width: self.width,
                                                          height: self.height))
            }
        }
    }

    /// BGRX 小端原始像素 → CGImage（纯函数，可单测）。
    ///
    /// ⚠️ bitmapInfo 语义经本机 PNG 落盘实证（勿凭文档直觉修改）：
    /// 线上字节流是 B,G,R,X（QEMU 按 red-shift=16 + 小端写出），
    /// `noneSkipFirst | byteOrder32Little` 的内存语义恰为 B,G,R,X —— 一字不差、零拷贝。
    /// 曾经的 `noneSkipLast`（无论是否带 32Little）都会错位：
    /// 无 32Little 时把字节 0 当红 → 红蓝互换（百度蓝按钮变红）；带 32Little 时跳过字节 0 → 整体偏青。
    nonisolated static func makeImage(from pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, pixels.count >= width * height * 4 else { return nil }
        return pixels.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> CGImage? in
            guard let base = raw.baseAddress else { return nil }
            guard let context = CGContext(data: UnsafeMutableRawPointer(mutating: base),
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                              | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            return context.makeImage()
        }
    }

    // MARK: - 发包

    private func sendRaw(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    /// 指针事件拦截器（Bliss 触摸路径）：设置后指针事件不再走 RFB，
    /// 交给调用方（QMP 触摸注入）。参数 = (x, y, buttonMask)
    var pointerInterceptor: ((Int, Int, UInt8) -> Void)?

    /// 当前 framebuffer 像素尺寸（QMP 触摸坐标换算基准）
    var framebufferSize: CGSize {
        CGSize(width: width, height: height)
    }

    func sendPointer(x: Int, y: Int, buttonMask: UInt8) {
        queue.async { [weak self] in
            guard let self, self.phase == .updates, self.width > 0, self.height > 0 else { return }
            let clampedX = max(0, min(self.width - 1, x))
            let clampedY = max(0, min(self.height - 1, y))
            if let interceptor = self.pointerInterceptor {
                interceptor(clampedX, clampedY, buttonMask)
                return
            }
            self.sendRaw(RFB.pointerEvent(x: clampedX, y: clampedY, buttonMask: buttonMask))
        }
    }

    func sendKey(keysym: UInt32, down: Bool) {
        queue.async { [weak self] in
            guard let self, self.phase == .updates else { return }
            self.sendRaw(RFB.keyEvent(keysym: keysym, down: down))
        }
    }
}
