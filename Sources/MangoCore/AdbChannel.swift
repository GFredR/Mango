import Foundation

/// adb 命令通道（Bliss 模板路径专用）。
///
/// 为什么不串口：Bliss 的 init 不再把 console shell 挂到 ttyS0（实测串口命令全部进空管道），
/// 而 adb 经 QEMU hostfwd 天然可用（模板路径启动即通，guest 内 adbd 默认监听 5555）。
/// 走 adb 二进制（Process）而非自实现协议：adb 定位策略与 QemuLocator 同款（常见路径扫描）。
enum AdbChannel {
    /// 常见安装位置的 adb 二进制探测（用户装过 Android SDK / brew 即可命中）
    static func locateBinary() -> String? {
        let candidates = [
            "/opt/local/bin/adb",                                       // MacPorts
            "/usr/local/bin/adb",                                       // brew x86
            "/opt/homebrew/bin/adb",                                    // brew arm64
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Android/sdk/platform-tools/adb").path,
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return path
        }
        // PATH 兜底
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for dir in path.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent("adb")
                if FileManager.default.fileExists(atPath: candidate.path) {
                    return candidate.path
                }
            }
        }
        return nil
    }

    enum AdbError: LocalizedError, Equatable {
        case binaryNotFound
        case connectFailed(String)
        case timeout
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .binaryNotFound:
                return "未找到 adb。请安装 Android platform-tools 或 brew install android-platform-tools"
            case .connectFailed(let detail):
                return "adb 连接失败：\(detail)"
            case .timeout:
                return "adb 命令超时"
            case .commandFailed(let detail):
                return "adb 命令失败：\(detail)"
            }
        }
    }

    /// 连接 guest 的 adbd（幂等；已连接返回成功）
    static func connect(port: UInt16, timeout: TimeInterval = 10) -> Result<Void, AdbError> {
        guard let adb = locateBinary() else { return .failure(.binaryNotFound) }
        switch run([adb, "connect", "127.0.0.1:\(port)"], timeout: timeout) {
        case .failure(let error):
            return .failure(error)
        case .success(let output):
            // adb connect 的成功措辞：connected to / already connected to
            if output.contains("connected"), !output.contains("cannot"), !output.contains("failed") {
                return .success(())
            }
            return .failure(.connectFailed(output))
        }
    }

    /// 在 guest 里执行 shell 命令（同步阻塞；调用方自行放后台队列）
    static func shell(port: UInt16, command: String, timeout: TimeInterval = 20) -> Result<String, AdbError> {
        guard let adb = locateBinary() else { return .failure(.binaryNotFound) }
        return run([adb, "-s", "127.0.0.1:\(port)", "shell", command], timeout: timeout)
    }

    /// 安装 APK：直接吃本机 apk 绝对路径（adb 从宿主侧 push 进 guest）。
    /// 返回输出文本——成功含 "Success"，失败含 `INSTALL_FAILED_*` / `Failure [...]` 等 guest 侧原因，
    /// 调用方据此给用户可读的失败归因。
    /// - Parameters:
    ///   - apkPath: 宿主上的 .apk 绝对路径（拖入/选择得到的本地文件）
    ///   - port: guest adbd 经 QEMU hostfwd 暴露的宿主端口（VMProcessManager.adbHostPort）
    ///   - timeout: 大 APK 安装可能耗时，默认 180s
    static func install(apkPath: String,
                       port: UInt16,
                       timeout: TimeInterval = 180) -> Result<String, AdbError> {
        guard let adb = locateBinary() else { return .failure(.binaryNotFound) }
        guard FileManager.default.fileExists(atPath: apkPath) else {
            return .failure(.commandFailed("APK 文件不存在：\(apkPath)"))
        }
        return run([adb, "-s", "127.0.0.1:\(port)", "install", "-r", apkPath], timeout: timeout)
    }

    /// 带 超时 的进程执行：超时 SIGKILL 并报 timeout（防 adb 卡死拖垮调用方）
    private static func run(_ arguments: [String], timeout: TimeInterval) -> Result<String, AdbError> {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: arguments[0])
        p.arguments = Array(arguments.dropFirst())
        let outPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = outPipe
        p.standardInput = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            return .failure(.commandFailed(error.localizedDescription))
        }
        // 超时看门狗：到点强杀（readabilityHandler 已把输出取走，kill 后 status 变化由 waitUntilExit 收割）
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { [weak p] in
            guard let p, p.isRunning else { return }
            Darwin.kill(p.processIdentifier, SIGKILL)
        }
        timer.resume()
        defer { timer.cancel() }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.terminationStatus == 0 else {
            return .failure(.commandFailed(output.isEmpty
                ? "退出码 \(p.terminationStatus)" : output))
        }
        return .success(output)
    }
}
