import Foundation

/// QMP 客户端：Bliss 模板路径的触摸注入通道。
///
/// 为什么：virtio-multitouch（真触摸屏，无光标 sprite）不接受 VNC 指针事件，
/// 唯一入口是 QMP `input-send-event`。协议字段已对本机 QEMU 11.1.2 的
/// query-qmp-schema 实测解析钉死（mtt = {type, slot, tracking-id, axis, value}）。
///
/// 传输层用 POSIX AF_UNIX（GuestConsole 同款已验证方案）：
/// NWConnection 的 unix 端点在本机实测连不上（实机踩坑，重试也无效）。
/// 连接带 1 秒间隔重试（App 启动 QMPClient 时 QEMU 可能还没建好 socket 文件）。
final class QMPClient {
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var trackingID = 0
    private var isDown = false
    private var stopped = false
    private let socketPath: String
    /// 主线程读；发送经串行队列
    private let sendQueue = DispatchQueue(label: "mango.qmp.send")

    @MainActor private(set) var isConnected = false

    var onDebug: ((String) -> Void)?

    /// 触摸坐标系上限：QEMU virtio-input 的 ABS 范围 0..0x7FFF
    static let absMax = 0x7FFF

    init(socketPath: String) {
        self.socketPath = socketPath
        // 连接+读循环放后台线程（阻塞式 connect/read，带重试）
        Thread.detachNewThread { [weak self] in
            self?.connectAndRead()
        }
    }

    func close() {
        lock.lock()
        stopped = true
        let fd = self.fd
        self.fd = -1
        lock.unlock()
        if fd >= 0 { Darwin.close(fd) }
    }

    // MARK: - 连接（后台线程）

    private func connectAndRead() {
        var attempt = 0
        while !isStopped(), attempt < 30 {
            attempt += 1
            let fd = openUnixSocket(path: socketPath)
            guard fd >= 0 else {
                Thread.sleep(forTimeInterval: 1.0)
                continue
            }
            lock.lock(); self.fd = fd; lock.unlock()
            TouchTrace.log("QMP 已连接（fd=\(fd)）")
            Task { @MainActor [weak self] in
                self?.isConnected = true
                self?.onDebug?("[QMP] 已连接")
            }
            send(command: ["execute": "qmp_capabilities"], onFD: fd)
            readLoop(fd)
            // readLoop 返回 = 连接断了：未停止则重连
            lock.lock(); self.fd = -1; lock.unlock()
            TouchTrace.log("QMP 连接断开，重连中")
            Task { @MainActor [weak self] in
                self?.isConnected = false
                self?.onDebug?("[QMP] 连接断开，重连中…")
            }
            attempt = 0 // 断线重连同样给足 30 次
        }
        if !isStopped() {
            TouchTrace.log("QMP 重试 30 次仍失败，放弃")
            Task { @MainActor [weak self] in
                self?.onDebug?("[QMP] 重试 30 次仍失败，放弃（重启虚拟机可恢复）")
            }
        }
    }

    private func isStopped() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    /// POSIX AF_UNIX 连接。成功返回 fd，失败 -1。
    private func openUnixSocket(path: String) -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let ok = path.withCString { p -> Bool in
            withUnsafeMutableBytes(of: &addr.sun_path) { dest in
                guard let base = dest.baseAddress else { return false }
                strncpy(base.assumingMemoryBound(to: CChar.self), p, dest.count - 1)
                return true
            }
        }
        guard ok else { Darwin.close(fd); return -1 }
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            Darwin.close(fd)
            return -1
        }
        return fd
    }

    /// 读循环：QMP 的应答/异步事件全部忽略，只借 read 阻塞感知断线。
    private func readLoop(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n <= 0 { return } // 0=对端关闭 -1=错误
            if let text = String(bytes: buffer[0..<n], encoding: .utf8),
               text.contains("\"error\"") {
                let errorText = text
                TouchTrace.log("QEMU 错误应答：\(errorText.prefix(200))")
                Task { @MainActor [weak self] in
                    self?.onDebug?("[QMP] 错误应答：\(errorText.prefix(200))")
                }
            }
        }
    }

    // MARK: - 发送

    private func send(command: [String: Any], onFD: Int32) {
        guard let data = try? JSONSerialization.data(withJSONObject: command) else { return }
        var framed = data
        framed.append(0x0A)
        framed.withUnsafeBytes { raw in
            _ = Darwin.write(onFD, raw.baseAddress, raw.count)
        }
    }

    /// VNC framebuffer 坐标（像素）→ virtio 触摸事件。
    /// 协议要点（QEMU 11.1.2 实测钉死）：
    /// - QAPI schema 要求 mtt 事件 axis/value 永远必填（begin/end 也带，尽管只发
    ///   SLOT+TRACKING_ID），缺了整批被 QAPI 静默拒绝
    /// - begin/end 不携带坐标，坐标只能经 data 事件（每次一轴）
    /// - down 序列：begin → data x → data y → btn touch down
    /// - Parameters:
    ///   - down: nil = 移动（保持当前按住状态）
    ///   - fbSize: framebuffer 像素尺寸（坐标换算基准）
    func pointerEvent(x: Int, y: Int, down: Bool?, fbWidth: Int, fbHeight: Int) {
        sendQueue.async { [weak self] in
            guard let self, !self.isStopped() else { return }
            self.lock.lock()
            let fd = self.fd
            let connected = fd >= 0
            let wasDown = self.isDown
            self.lock.unlock()
            guard connected, fbWidth > 0, fbHeight > 0 else {
                TouchTrace.log(connected
                    ? "DROP：fb 尺寸非法 \(fbWidth)x\(fbHeight)"
                    : "DROP：QMP 未连接（fd=\(fd)）")
                return
            }
            let ax = max(0, min(Self.absMax, x * Self.absMax / fbWidth))
            let ay = max(0, min(Self.absMax, y * Self.absMax / fbHeight))
            var events: [[String: Any]] = []
            if down == true, wasDown {
                // VNC 无法区分 mouseDown 与 mouseDragged（buttonMask 同为 1）：
                // 已按住时再收到 mask=1 视为拖动，走移动事件，否则会重复 begin
                // （trackingID++ + begin 刷屏）把第一次点击打断——实机踩坑
                TouchTrace.log("down 归一为拖动 x=\(x) y=\(y)")
                events.append(self.mtt("data", axis: "x", value: ax))
                events.append(self.mtt("data", axis: "y", value: ay))
            } else if down == true {
                self.lock.lock()
                self.trackingID += 1
                self.isDown = true
                self.lock.unlock()
                events.append(self.mtt("begin", axis: "x", value: ax))
                events.append(self.mtt("data", axis: "x", value: ax))
                events.append(self.mtt("data", axis: "y", value: ay))
                events.append(self.btn(true))
            } else if down == false {
                self.lock.lock()
                self.isDown = false
                self.lock.unlock()
                events.append(self.btn(false))
                events.append(self.mtt("end", axis: "x", value: ax))
            } else {
                guard wasDown else { return } // 悬停移动：触摸屏语义无悬停，丢弃
                events.append(self.mtt("data", axis: "x", value: ax))
                events.append(self.mtt("data", axis: "y", value: ay))
            }
            self.lock.lock()
            let payload = ["execute": "input-send-event",
                           "arguments": ["events": events]] as [String: Any]
            self.lock.unlock()
            guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
            var framed = data
            framed.append(0x0A)
            framed.withUnsafeBytes { raw in
                _ = Darwin.write(fd, raw.baseAddress, raw.count)
            }
        }
    }

    private func mtt(_ type: String, axis: String, value: Int) -> [String: Any] {
        ["type": "mtt",
         "data": ["type": type, "slot": 0, "tracking-id": trackingID,
                  "axis": axis, "value": value]]
    }

    private func btn(_ down: Bool) -> [String: Any] {
        ["type": "btn", "data": ["button": "touch", "down": down]]
    }
}
