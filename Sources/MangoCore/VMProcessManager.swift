import AppKit
import Foundation

enum VMError: LocalizedError {
    case qemuNotFound
    case alreadyRunning
    case launchUnderlying(Error)

    var errorDescription: String? {
        switch self {
        case .qemuNotFound:
            return "未找到 qemu-system-x86_64。请先安装：brew install qemu"
        case .alreadyRunning:
            return "虚拟机已在运行中"
        case .launchUnderlying(let error):
            return "无法启动 QEMU：\(error.localizedDescription)"
        }
    }
}

/// QEMU 进程管理：启动 / 停止 / 日志采集。
/// @MainActor：状态只在主线程变更；QEMU 输出经 readabilityHandler 汇回主线程。
@MainActor
final class VMProcessManager: ObservableObject {
    @Published private(set) var status: VMStatus = .idle
    @Published private(set) var logLines: [String] = []
    @Published private(set) var qemuBinaryPath: String?
    /// 本次运行实际使用的 adb 宿主端口（动态分配，M4 安装器从这里连）
    @Published private(set) var adbHostPort: UInt16 = 5555
    /// 本次运行实际使用的 VNC 宿主端口（动态分配；孤儿 QEMU 可能占着 5901，实机踩坑）
    @Published private(set) var vncHostPort: UInt16 = 5901

    init() {
        // App 退出时带上 QEMU 子进程，否则孤儿会累积占端口吃 CPU（实机踩坑）
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.stop()
        }
    }

    private var process: Process?
    private let maxLogChunks = 400

    var qemuAvailable: Bool { qemuBinaryPath != nil }

    func refreshQemu() {
        // 设置里手工指定的路径优先（vm.qemuPath）
        let custom = UserDefaults.standard.string(forKey: "vm.qemuPath") ?? ""
        if !custom.isEmpty && FileManager.default.fileExists(atPath: custom) {
            qemuBinaryPath = custom
            return
        }
        qemuBinaryPath = QemuLocator.locate()
    }

    /// 启动虚拟机。
    /// - isoURL：Android-x86 Live/安装 ISO（M2 阶段主路径）
    /// - diskImage：qcow2 系统盘（安装流程落地后启用）
    func start(config: DeviceConfig,
               isoURL: URL?,
               diskImage: URL? = nil) throws {
        guard let qemu = qemuBinaryPath else { throw VMError.qemuNotFound }
        guard process == nil else { throw VMError.alreadyRunning }

        // 先清理上次遗留的孤儿 QEMU（带 -name mango 标记，只杀自己的）
        let cleaned = OrphanCleaner.terminateLeftovers()
        if !cleaned.isEmpty {
            appendLog("[清理] 已结束遗留 QEMU：\(cleaned.map(String.init).joined(separator: ", "))")
        }

        // virgl 需要 QEMU 构建带 egl-headless（MacPorts/部分构建没有）→ 自动回退软件渲染
        let effectiveBackend = Self.effectiveBackend(
            configured: config.graphicsBackend,
            displayHelp: Self.displayHelpOutput(qemuPath: qemu)
        )
        if effectiveBackend != config.graphicsBackend {
            appendLog("⚠️ 本机 QEMU 不支持 virgl（缺 egl-headless），已自动回退软件渲染")
        }
        let effectiveConfig = DeviceConfig(cpuCores: config.cpuCores,
                                           memoryGB: config.memoryGB,
                                           graphicsBackend: effectiveBackend)

        // 从 ISO 抽取 kernel/initrd 直启（绕过 GRUB 默认条目的黑屏坑）
        var bootAssets: ISOBootAssets.Assets?
        if let iso = isoURL {
            do {
                let directory = ISOBootAssets.assetsDirectory(for: iso, base: AppPaths.baseDirectory)
                bootAssets = try ISOBootAssets.extract(from: iso, into: directory)
                appendLog("[引导] 已抽取内核直启（软件渲染 + 跳过设置向导）")
            } catch {
                appendLog("⚠️ 内核抽取失败，回退 GRUB 引导：\(error.localizedDescription)")
            }
        }

        // adb 转发端口：从 5555 起找空闲端口（孤儿 QEMU 可能占着 5555，实机踩坑）
        guard let adbPort = PortAllocator.firstFreePort(startingAt: 5555) else {
            status = .failed("5555–5564 端口全部被占用，无法建立 adb 转发")
            throw VMError.launchUnderlying(
                NSError(domain: "Mango", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "adb 转发端口分配失败"])
            )
        }
        adbHostPort = adbPort

        // VNC 端口同样动态分配（孤儿占着 5901 时，客户端连到的是旧画面——"闪了一下"之谜）
        guard let vncPort = PortAllocator.firstFreePort(startingAt: 5901) else {
            status = .failed("5901–5910 端口全部被占用，无法建立 VNC 画面")
            throw VMError.launchUnderlying(
                NSError(domain: "Mango", code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "VNC 端口分配失败"])
            )
        }
        vncHostPort = vncPort

        let args = QEMUCommandBuilder.buildArguments(config: effectiveConfig,
                                                     diskImage: diskImage,
                                                     installISO: isoURL,
                                                     bootAssets: bootAssets,
                                                     adbHostPort: adbPort,
                                                     vncPort: vncPort)
        appendLog("$ qemu-system-x86_64 " + args.joined(separator: " "))

        let p = Process()
        p.executableURL = URL(fileURLWithPath: qemu)
        p.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        p.terminationHandler = { [weak self] proc in
            Task { @MainActor [weak self] in
                guard let self, self.process === proc else { return }
                self.process = nil
                if proc.terminationStatus == 0 {
                    self.status = .idle
                    self.appendLog("[QEMU 正常退出]")
                } else {
                    self.status = .failed("QEMU 异常退出（码 \(proc.terminationStatus)），详见日志")
                }
            }
        }

        // 必须在 run() 之前挂好，否则 QEMU 毫秒级秒退时
        // terminationHandler 先触发、process 还是 nil，死亡事件会被守卫吞掉（实机踩坑）
        process = p

        do {
            try p.run()
        } catch {
            process = nil
            status = .failed("无法启动 QEMU：\(error.localizedDescription)")
            throw VMError.launchUnderlying(error)
        }

        pipe(outPipe.fileHandleForReading)
        pipe(errPipe.fileHandleForReading)
        status = .running
    }

    /// 优雅停止：SIGTERM，3 秒未退再 SIGKILL
    func stop() {
        guard let p = process else { return }
        status = .stopping
        appendLog("[发送 SIGTERM]")
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let p2 = self.process, p2.isRunning else { return }
                self.appendLog("[3 秒未退出，发送 SIGKILL]")
                Darwin.kill(p2.processIdentifier, SIGKILL)
            }
        }
    }

    // MARK: - 后端能力探测

    /// 纯函数：根据 -display help 输出决定实际后端（可单测）
    nonisolated static func effectiveBackend(configured: DeviceConfig.GraphicsBackend,
                                             displayHelp: String) -> DeviceConfig.GraphicsBackend {
        guard configured == .virgl else { return configured }
        return displayHelp.contains("egl-headless") ? .virgl : .swiftShader
    }

    /// 跑一次 qemu -display help 拿后端列表（快速、无副作用）
    static func displayHelpOutput(qemuPath: String) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: qemuPath)
        p.arguments = ["-display", "help"]
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
        } catch {
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func pipe(_ handle: FileHandle) {
        handle.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty {
                h.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor [weak self] in
                self?.appendLog(text)
            }
        }
    }

    /// 供外部（VNC 客户端等）写日志
    func log(_ text: String) {
        appendLog(text)
    }

    private func appendLog(_ text: String) {
        logLines.append(text)
        if logLines.count > maxLogChunks {
            logLines.removeFirst(logLines.count - maxLogChunks)
        }
    }
}
