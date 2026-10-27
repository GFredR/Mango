import Foundation

/// 宿主端口分配：启动 QEMU 前探测空闲端口。
///
/// 为什么需要：hostfwd 固定 5555 时，若上一次运行残留的孤儿 QEMU（App 崩溃/Xcode 停止
/// 都不会杀子进程）还占着端口，QEMU 会报
/// `Could not set up host forwarding rule 'tcp::5555-:5555'` 直接退出（实机踩坑）。
enum PortAllocator {
    /// 用 POSIX bind 探测端口是否可用（瞬时占用，用完即关）。
    /// ⚠️ 必须绑 0.0.0.0（通配符）：QEMU hostfwd 绑的是 *:端口；
    /// 若探针绑 127.0.0.1，BSD 语义下在双方都有 SO_REUSEADDR 时会误判"空闲"，
    /// 随后 QEMU 用通配符绑定失败（实机踩坑）。
    static func isPortFree(_ port: UInt16) -> Bool {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    /// 从起始端口向上找第一个空闲端口；全部被占则返回 nil
    static func firstFreePort(startingAt start: UInt16, tries: Int = 10) -> UInt16? {
        var port = start
        for _ in 0..<tries {
            if isPortFree(port) { return port }
            guard port < UInt16.max else { break }
            port += 1
        }
        return nil
    }
}
