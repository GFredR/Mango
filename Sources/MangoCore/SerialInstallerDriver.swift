import Foundation

/// Android-x86 安装器的串口驱动（POSIX AF_UNIX，专用队列阻塞读）。
/// 一次性用途：AUTO_INSTALL=force 安装全程零交互，唯一阻塞点是安装完成的
/// 「Congratulations」对话框——本驱动监视到它后发送 Down+Enter 选择 Reboot；
/// 配合 QEMU -no-reboot，guest 重启 = QEMU 退出 = 安装结束的天然信号。
final class SerialInstallerDriver {
    private var fd: Int32 = -1
    private let queue = DispatchQueue(label: "mango.installer.serial")
    private var buffer = ""
    private var finished = false
    private let lock = NSLock()

    /// 安装器输出（主线程；dialog 重绘较多，接入方自行过滤）
    var onOutput: ((String) -> Void)?
    /// 已发送 Reboot 选择（主线程）；QEMU 将在数秒内退出
    var onRebootRequested: (() -> Void)?

    func connect(path: String) {
        queue.async { [weak self] in
            guard let self, self.fd < 0 else { return }
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            var pathBytes = Array(path.utf8)
            pathBytes.append(0) // null 结尾
            pathBytes.prefix(104).withUnsafeBufferPointer { src in
                withUnsafeMutableBytes(of: &addr.sun_path) { dest in
                    let n = min(src.count, dest.count)
                    _ = memcpy(dest.baseAddress, src.baseAddress!, n)
                }
            }
            let connectResult = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard connectResult == 0 else {
                close(fd)
                return
            }
            self.fd = fd
            self.readLoop()
        }
    }

    /// 专用队列上的阻塞读循环：串口是低速字节流，阻塞读最简单可靠
    private func readLoop() {
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &buf, buf.count)
        if n > 0 {
            let text = String(decoding: buf[0..<n], as: UTF8.self)
            lock.lock()
            buffer += text
            let shouldFinish: Bool
            if !finished && buffer.contains("Congratulations") {
                finished = true
                shouldFinish = true
            } else {
                shouldFinish = false
            }
            lock.unlock()
            DispatchQueue.main.async { [weak self] in self?.onOutput?(text) }
            if shouldFinish {
                scheduleRebootSelection()
                return
            }
            queue.async { [weak self] in self?.readLoop() }
        }
        // n <= 0：guest 侧关闭或出错，结束循环
    }

    private func scheduleRebootSelection() {
        DispatchQueue.main.async { [weak self] in self?.onRebootRequested?() }
        queue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            // Down 移到 Reboot 项，回车确认；-no-reboot 让 QEMU 随之退出
            _ = self?.sendRaw([0x1b, 0x5b, 0x42])
            self?.queue.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                _ = self?.sendRaw([0x0d])
            }
        }
    }

    private func sendRaw(_ bytes: [UInt8]) -> Bool {
        guard fd >= 0 else { return false }
        return bytes.withUnsafeBufferPointer { p in
            write(fd, p.baseAddress, p.count) == p.count
        }
    }

    func close_() {
        queue.async { [weak self] in
            guard let self, self.fd >= 0 else { return }
            close(self.fd)
            self.fd = -1
        }
    }

    deinit {
        if fd >= 0 {
            close(fd)
        }
    }
}
