import Foundation

/// 孤儿 QEMU 清理：识别并结束 Mango 遗留的 QEMU 子进程。
///
/// 为什么需要：App 崩溃/被 Xcode 停止/强退都不会杀 QEMU 子进程，孤儿会占着
/// hostfwd/VNC 端口并吃 CPU，导致下一次启动失败或画面劫持（实机踩坑，pitfalls 09/追补）。
///
/// 识别方式：Mango 启动的 QEMU 带有 `-name mango` 标记（QEMUCommandBuilder 注入），
/// 清理时只匹配「qemu-system-x86_64 + 该标记」的进程，**不碰用户其他的虚拟机**。
enum OrphanCleaner {
    /// Mango QEMU 的命令行标记
    static let marker = "-name mango"

    /// 从 `ps -axo pid=,command=` 输出中解析出 Mango 孤儿的 PID（纯函数，可单测）
    static func parseMangoPIDs(from psOutput: String, excluding: Set<Int> = []) -> [Int] {
        var pids: [Int] = []
        for line in psOutput.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2, let pid = Int(parts[0]) else { continue }
            let command = parts[1]
            guard command.contains("qemu-system-x86_64"),
                  command.contains(marker) else { continue }
            if !excluding.contains(pid) {
                pids.append(pid)
            }
        }
        return pids
    }

    static func isAlive(_ pid: Int) -> Bool {
        Darwin.kill(pid_t(pid), 0) == 0
    }

    /// 结束所有 Mango 孤儿：SIGTERM → 宽限 0.5 秒 → 未退出的 SIGKILL。
    /// 返回被处理的 PID 列表（供日志展示）。
    @discardableResult
    static func terminateLeftovers(excluding: Set<Int> = []) -> [Int] {
        let pids = runPsAndParse(excluding: excluding)
        guard !pids.isEmpty else { return [] }

        for pid in pids {
            Darwin.kill(pid_t(pid), SIGTERM)
        }
        Thread.sleep(forTimeInterval: 0.5)
        for pid in pids where isAlive(pid) {
            Darwin.kill(pid_t(pid), SIGKILL)
        }
        return pids
    }

    private static func runPsAndParse(excluding: Set<Int>) -> [Int] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,command="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return parseMangoPIDs(from: String(decoding: data, as: UTF8.self), excluding: excluding)
    }
}
