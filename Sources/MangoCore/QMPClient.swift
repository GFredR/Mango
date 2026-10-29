import Foundation
import Network

/// QMP 客户端：Bliss 模板路径的触摸注入通道。
///
/// 为什么：virtio-input-multi-touch（真触摸屏，无光标 sprite）不接受 VNC 指针事件，
/// 唯一入口是 QMP `input-send-event`。协议字段已对本机 QEMU 11.1.2 的
/// query-qmp-schema 实测解析钉死（mtt = {type, slot, tracking-id, axis, value}）。
final class QMPClient {
    private let queue = DispatchQueue(label: "mango.qmp")
    private var connection: NWConnection?
    private var trackingID = 0
    private var isDown = false
    private(set) var isConnected = false

    var onDebug: ((String) -> Void)?

    /// 触摸坐标系上限：QEMU virtio-input 的 ABS 范围 0..0x7FFF
    static let absMax = 0x7FFF

    init(socketPath: String) {
        let endpoint = NWEndpoint.unix(path: socketPath)
        let conn = NWConnection(to: endpoint, using: .tcp)
        connection = conn
        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isConnected = true
                    self.onDebug?("[QMP] 已连接")
                    // QMP 握手：先等问候语再协商，简化为直接发送（QEMU 容忍）
                    self.send(command: ["execute": "qmp_capabilities"])
                case .failed(let error):
                    self.onDebug?("[QMP] 连接失败：\(error.localizedDescription)")
                default:
                    break
                }
            }
        }
        receiveLoop(conn)
        conn.start(queue: queue)
    }

    func close() {
        connection?.cancel()
        connection = nil
        isConnected = false
    }

    private func receiveLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, _, error in
            guard let self, self.connection === conn else { return }
            if let error {
                Task { @MainActor [weak self] in
                    self?.onDebug?("[QMP] 读错误：\(error.localizedDescription)")
                }
                return
            }
            if let data, !data.isEmpty {
                // 异步事件/应答只做错误检测，成功应答静默
                if let text = String(data: data, encoding: .utf8),
                   text.contains("\"error\"") {
                    Task { @MainActor [weak self] in
                        self?.onDebug?("[QMP] 错误应答：\(text.prefix(160))")
                    }
                }
                self.receiveLoop(conn)
            }
        }
    }

    private func send(command: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: command) else { return }
        var framed = data
        framed.append(0x0A)
        connection?.send(content: framed, completion: .contentProcessed { _ in })
    }

    /// VNC framebuffer 坐标（像素）→ virtio 触摸事件。
    /// 协议要点（QEMU 11.1.2 实测钉死）：
    /// - QAPI schema 要求 mtt 事件 axis/value 永远必填（begin/end 也要带，尽管只被
    ///   用来发 SLOT+TRACKING_ID），缺了整批被 QAPI 拒绝且无感知
    /// - begin/end 不携带坐标，坐标只能经 data 事件（每次一轴）
    /// - down 序列：begin → data x → data y → btn touch down
    /// - Parameters:
    ///   - down: nil = 移动（保持当前按住状态）
    ///   - fbSize: framebuffer 像素尺寸（坐标换算基准）
    func pointerEvent(x: Int, y: Int, down: Bool?, fbWidth: Int, fbHeight: Int) {
        guard isConnected, fbWidth > 0, fbHeight > 0 else { return }
        let ax = max(0, min(Self.absMax, x * Self.absMax / fbWidth))
        let ay = max(0, min(Self.absMax, y * Self.absMax / fbHeight))
        var events: [[String: Any]] = []
        if down == true {
            trackingID += 1
            isDown = true
            events.append(mtt("begin", axis: "x", value: ax))
            events.append(mtt("data", axis: "x", value: ax))
            events.append(mtt("data", axis: "y", value: ay))
            events.append(btn(true))
        } else if down == false {
            events.append(btn(false))
            events.append(mtt("end", axis: "x", value: ax))
            isDown = false
        } else {
            guard isDown else { return } // 悬停移动：触摸屏语义无悬停，丢弃
            events.append(mtt("data", axis: "x", value: ax))
            events.append(mtt("data", axis: "y", value: ay))
        }
        send(command: ["execute": "input-send-event",
                       "arguments": ["events": events]])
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
