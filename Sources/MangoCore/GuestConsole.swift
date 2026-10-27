import Foundation

/// Android guest 的通用串口命令通道（POSIX AF_UNIX）。
///
/// 协议：连上后先发 `stty -echo` 关掉 tty 回显（否则每条命令的字面回显会干扰解析）；
/// 之后每条命令发 `<命令>\necho __MANGODONE<序号>_$?__\n`，
/// 读到 `__mangodone<序号>_<数字>__` 即认为完成（数字只来自展开的 $?）。
/// 串行执行：前一条未完成/未超时前不放下一条。
///
/// ⚠️ 这台 guest 的串口 tty 开着 iuclc（输入强制转小写，实测 ABCDEF→abcdef），
/// 且 stty -echo 关不掉回显——所以标记必须全小写；回显行含 `$?` 字面量不会误命中数字正则。
///
/// ⚠️ 线程模型（两个实机坑换来的）：
/// - 阻塞式 read 必须跑在**专用线程**上——曾放在串行 DispatchQueue 里，把队列长期占住，
///   超时守卫等 asyncAfter 永远轮不到执行，命令挂死；
/// - 超时守卫必须挂在主队列，且完成码解析用**前缀剥离**而非 split("_")
///   （`__MANGODONE1__0__` 按下划线 split 会切出空串，guard 静默 return 同样挂死）。
final class GuestConsole {
    private var fd: Int32 = -1
    private let queue = DispatchQueue(label: "mango.guest.console")
    private let stateLock = NSLock()
    private var buffer = ""
    private var seq = 0
    private var ready = false // stty -echo 已生效

    private struct Pending {
        let prefix: String          // "__mangodone<seq>__"
        let commandEcho: String     // 小写化的命令文本（tty 回显过滤用）
        let startedAt: Date
        let timeout: TimeInterval
        let completion: (Result<String, Error>) -> Void
    }
    private var pending: Pending?

    /// 调试钩子：原始串口输出与连接状态变化（主线程）
    var onDebug: ((String) -> Void)?

    private func debug(_ text: String) {
        DispatchQueue.main.async { [weak self] in self?.onDebug?(text) }
    }

    enum ConsoleError: LocalizedError {
        case notConnected
        case timeout
        case busy
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .notConnected: return "串口未连接（guest 未运行或尚未就绪）"
            case .timeout: return "guest 命令超时（可能系统尚未启动完成）"
            case .busy: return "上一条命令尚未完成"
            case .commandFailed(let detail): return "guest 命令失败：\(detail)"
            }
        }
    }

    func connect(path: String) {
        queue.async { [weak self] in
            guard let self, self.fd < 0 else { return }
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            var pathBytes = Array(path.utf8)
            pathBytes.append(0)
            pathBytes.prefix(104).withUnsafeBufferPointer { src in
                withUnsafeMutableBytes(of: &addr.sun_path) { dest in
                    let n = min(src.count, dest.count)
                    _ = memcpy(dest.baseAddress, src.baseAddress!, n)
                }
            }
            let ok = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard ok == 0 else {
                Darwin.close(fd)
                // guest 未起/控制台服务未就绪：稍后重连
                self.queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                    self?.connect(path: path)
                }
                return
            }
            self.fd = fd
            debug("已连接（fd=\(fd)）")
            // 关回显；stty 自身的那次回显落在 ready 之前的缓冲里，置 ready 时一并丢弃
            _ = self.sendRaw("stty -echo\n")
            self.startReaderThread()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                self.stateLock.lock()
                self.buffer = ""
                self.ready = true
                self.stateLock.unlock()
            }
        }
    }

    /// 阻塞式 read 跑在专用线程；读到数据后把解析工作投回串行队列
    private func startReaderThread() {
        let thread = Thread { [weak self] in
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                guard let self else { return }
                let fd = self.currentFD()
                guard fd >= 0 else { return }
                let n = read(fd, &buf, buf.count)
                guard n > 0 else {
                    // guest 侧断开（QEMU 退出）
                    DispatchQueue.main.async {
                        self.handleDisconnect()
                    }
                    return
                }
                let text = String(decoding: buf[0..<n], as: UTF8.self)
                self.queue.async {
                    self.stateLock.lock()
                    self.buffer += text
                    self.stateLock.unlock()
                    self.debug("RAW +\(n)B: \(String(text.suffix(120)))")
                    self.checkPending()
                }
            }
        }
        thread.stackSize = 1 << 20
        thread.name = "mango.guest.console.reader"
        thread.start()
    }

    private func currentFD() -> Int32 {
        queue.sync { fd }
    }

    private func handleDisconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            if self.fd >= 0 { Darwin.close(self.fd) }
            self.fd = -1
            self.ready = false
            self.failPending(ConsoleError.notConnected)
        }
    }

    private func checkPending() {
        stateLock.lock()
        guard let p = pending else {
            stateLock.unlock()
            return
        }
        let prefix = p.prefix
        let regex = "__mangodone[0-9]+__([0-9]+)__"
        guard let range = buffer.range(of: regex, options: .regularExpression) else {
            stateLock.unlock()
            return
        }
        let match = String(buffer[range])
        // 完成码 = match 剥掉 "__MANGODONE<seq>__" 前缀与尾部 "__"（勿用 split，见类注释）
        var codeStr = ""
        if match.hasPrefix(prefix) {
            codeStr = String(match.dropFirst(prefix.count).dropLast(2))
        }
        guard let code = Int(codeStr) else {
            stateLock.unlock()
            return
        }
        var response = String(buffer[buffer.startIndex..<range.lowerBound])
        buffer.removeSubrange(buffer.startIndex..<range.upperBound)
        pending = nil
        stateLock.unlock()
        // 回显过滤：stty -echo 在这台 guest 的 tty 上无效，响应里会混入命令本身的回显行
        // （iuclc 把输入转小写，所以回显行 = 命令的小写形式；标记行也一并剔除）
        response = response
            .components(separatedBy: "\n")
            .filter { line in
                let l = line.lowercased()
                return !l.contains(p.commandEcho) && !l.contains("mangodone")
            }
            .joined(separator: "\n")
        let result: Result<String, Error> = code == 0
            ? .success(Self.clean(response))
            : .failure(ConsoleError.commandFailed(Self.clean(response)))
        DispatchQueue.main.async { p.completion(result) }
    }

    private func failPending(_ error: Error) {
        stateLock.lock()
        guard let p = pending else {
            stateLock.unlock()
            return
        }
        pending = nil
        stateLock.unlock()
        DispatchQueue.main.async { p.completion(.failure(error)) }
    }

    /// 清洗 console 输出：剥 ANSI/控制字符/空字符
    nonisolated static func clean(_ text: String) -> String {
        var t = text.replacingOccurrences(
            of: "\\x1b\\[[0-9;?]*[a-zA-Z]|\\x1b[()][A-B0]|\\x1b[>=]|\\x0f|\\x0e|\\r",
            with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "\u{0}", with: "")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 纯函数：完成标记的前缀（可单测）。全小写——串口 tty 的 iuclc 会把输入转小写
    nonisolated static func markerPrefix(for seq: Int) -> String { "__mangodone\(seq)__" }

    /// 纯函数：从 `ime list -a` 输出提取 Trime 的 mId（可单测）
    nonisolated static func extractTrimeId(from imeListOutput: String) -> String? {
        guard let range = imeListOutput.range(of: "mId=(com\\.osfans\\.trime/[^\\s]+)",
                                              options: .regularExpression) else { return nil }
        return String(imeListOutput[range]).replacingOccurrences(of: "mId=", with: "")
    }

    /// 执行 guest 命令（串行）；completion 在主线程
    func run(_ command: String,
             timeout: TimeInterval = 30,
             completion: @escaping (Result<String, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            var newPrefix: String?
            self.stateLock.lock()
            let isReady = self.fd >= 0 && self.ready
            let busy = self.pending != nil
            if isReady && !busy {
                self.seq += 1
                let prefix = Self.markerPrefix(for: self.seq)
                newPrefix = prefix
                self.pending = Pending(prefix: prefix,
                                       commandEcho: command.lowercased(),
                                       startedAt: Date(),
                                       timeout: timeout,
                                       completion: completion)
            }
            self.stateLock.unlock()
            guard isReady else {
                DispatchQueue.main.async { completion(.failure(ConsoleError.notConnected)) }
                return
            }
            guard !busy else {
                DispatchQueue.main.async { completion(.failure(ConsoleError.busy)) }
                return
            }
            guard let prefix = newPrefix else { return }
            let payload = "\(command)\necho \(prefix)$?__\n"
            guard self.sendRaw(payload) else {
                self.failPending(ConsoleError.notConnected)
                return
            }
            // 超时守卫挂主队列（串行队列会被阻塞式 read 占住，永远轮不到——实机踩坑）
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.stateLock.lock()
                let hit = self.pending?.prefix == prefix
                    && Date().timeIntervalSince(self.pending!.startedAt) >= timeout
                self.stateLock.unlock()
                guard hit else { return }
                self.queue.async { [weak self] in
                    self?.failPending(ConsoleError.timeout)
                }
            }
        }
    }

    private func sendRaw(_ text: String) -> Bool {
        guard fd >= 0 else { return false }
        let bytes = Array(text.utf8)
        return bytes.withUnsafeBufferPointer { p in
            write(fd, p.baseAddress, p.count) == p.count
        }
    }

    func close() {
        queue.async { [weak self] in
            guard let self else { return }
            if self.fd >= 0 { Darwin.close(self.fd) }
            self.fd = -1
            self.ready = false
            self.failPending(ConsoleError.notConnected)
        }
    }
}

/// 极简单文件 HTTP 服务：把宿主机上的一个文件经 NAT（10.0.2.2:<port>）喂给 guest。
/// 任何 GET 都返回该文件（一次性用途，用完即停）。
final class LocalFileServer {
    private var listenerFD: Int32 = -1
    private let queue = DispatchQueue(label: "mango.local.http")
    private var currentFileURL = URL(fileURLWithPath: "/dev/null")
    private(set) var port: UInt16 = 0

    /// 在 127.0.0.1 上监听内核分配的空闲端口并开始服务 fileURL
    func start(fileURL: URL) throws {
        currentFileURL = fileURL
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: "Mango.HTTP", code: 1) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, listen(fd, 2) == 0 else {
            Darwin.close(fd)
            throw NSError(domain: "Mango.HTTP", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "本地 HTTP 服务监听失败"])
        }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        var actual = sockaddr_in()
        getsockname(fd, withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { $0 }
        }, &len)
        port = UInt16(bigEndian: actual.sin_port)
        listenerFD = fd
        queue.async { [weak self] in self?.acceptLoop() }
    }

    private func acceptLoop() {
        guard listenerFD >= 0 else { return }
        let client = accept(listenerFD, nil, nil)
        guard client >= 0 else { return }
        var req = [UInt8](repeating: 0, count: 4096)
        _ = read(client, &req, req.count)
        guard let data = try? Data(contentsOf: currentFileURL) else {
            Darwin.close(client)
            queue.async { [weak self] in self?.acceptLoop() }
            return
        }
        let header = "HTTP/1.0 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        let head = Array(header.utf8)
        head.withUnsafeBufferPointer { p in
            _ = write(client, p.baseAddress, p.count)
        }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let n = write(client, base + offset, min(65536, data.count - offset))
                guard n > 0 else { break }
                offset += n
            }
        }
        Darwin.close(client)
        queue.async { [weak self] in self?.acceptLoop() }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self, self.listenerFD >= 0 else { return }
            Darwin.close(self.listenerFD)
            self.listenerFD = -1
        }
    }

    deinit {
        if listenerFD >= 0 { Darwin.close(listenerFD) }
    }
}
