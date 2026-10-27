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
    /// 安装模式运行中（首次启动把 Android 装进磁盘；画布据此显示安装状态）
    @Published private(set) var isInstalling = false
    /// 安装器串口输出的清洗文本（画布实时显示，等价 MuMu 的安装进度界面）
    @Published private(set) var installLines: [String] = []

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
    private var installerDriver: SerialInstallerDriver?
    private var lastConfig: DeviceConfig?
    private var lastISO: URL?
    /// 安装在飞标志：从启动安装到 QEMU 退出为止；用于区分「装完退出」与「装到一半被打断」
    private var installInFlight = false
    private var installRebootRequested = false
    private var installMilestones: Set<String> = []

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
    /// - isoURL：Android-x86 Live/安装 ISO（首次安装时必需；已安装后仅用于重新抽取内核资产）
    /// - diskImage：外部指定的 qcow2（一般不用；系统盘固定走 AppPaths.systemDiskURL）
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

        // ── 持久化编排：磁盘不存在 → 全自动安装；存在 → 从磁盘引导（数据持久化）──
        let systemDisk = diskImage ?? AppPaths.systemDiskURL
        let installing = !FileManager.default.fileExists(atPath: systemDisk.path)
        let bootTarget: QEMUCommandBuilder.BootTarget
        var effectiveISO = isoURL

        if installing {
            guard let iso = isoURL else {
                status = .failed("首次启动需要 Android-x86 安装镜像（ISO）")
                throw VMError.launchUnderlying(
                    NSError(domain: "Mango", code: 3,
                            userInfo: [NSLocalizedDescriptionKey: "缺少安装镜像"])
                )
            }
            try Self.createSystemDisk(qemuPath: qemu, at: systemDisk)
            isInstalling = true
            installInFlight = true
            installRebootRequested = false
            installMilestones = []
            installLines = []
            lastConfig = config
            lastISO = isoURL
            bootTarget = .autoInstall
            appendLog("[安装] 首次启动：正在把 Android 系统安装到虚拟磁盘（一次性，约 3-5 分钟），完成后自动重启进入系统")
        } else {
            isInstalling = false
            bootTarget = .persistent(srcPath: ISOBootAssets.installedSrcPath(for: isoURL))
            appendLog("[引导] 从已安装的系统盘启动（数据持久化）")
        }

        // 从 ISO 抽取 kernel/initrd 直启（缓存于 boot-assets；已安装后可无 ISO 复用缓存）
        var bootAssets: ISOBootAssets.Assets?
        if let iso = effectiveISO {
            do {
                let directory = ISOBootAssets.assetsDirectory(for: iso, base: AppPaths.baseDirectory)
                bootAssets = try ISOBootAssets.extract(from: iso, into: directory)
                appendLog("[引导] 已抽取内核直启")
            } catch {
                appendLog("⚠️ 内核抽取失败，回退 GRUB 引导：\(error.localizedDescription)")
            }
        } else if case .persistent = bootTarget {
            // 无 ISO 时尝试从既有 boot-assets 缓存取（取目录名任一即可）
            bootAssets = Self.cachedBootAssets(base: AppPaths.baseDirectory)
            if bootAssets == nil {
                appendLog("⚠️ 无内核缓存且未选 ISO，将从磁盘自带 GRUB 引导")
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
                                                     diskImage: systemDisk,
                                                     installISO: effectiveISO,
                                                     bootAssets: bootAssets,
                                                     adbHostPort: adbPort,
                                                     vncPort: vncPort,
                                                     bootTarget: bootTarget)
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
                self.installerDriver?.close_()
                self.installerDriver = nil

                // 安装在飞：区分「装完选了 Reboot」与「装到一半被打断」
                if self.installInFlight {
                    self.installInFlight = false
                    self.isInstalling = false
                    if self.installRebootRequested && proc.terminationStatus == 0 {
                        self.appendLog("[安装] 完成！正在自动重启进入已安装的系统…")
                        self.status = .idle
                        if let config = self.lastConfig {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                                guard let self, self.process == nil else { return }
                                do {
                                    try self.start(config: config, isoURL: self.lastISO)
                                } catch {
                                    self.status = .failed("安装后自动启动失败：\(error.localizedDescription)")
                                }
                            }
                        }
                        return
                    }
                    // 中断（用户退出/崩溃）：半截系统盘直接删掉，下次重新安装
                    try? FileManager.default.removeItem(at: AppPaths.systemDiskURL)
                    self.appendLog("[安装] 安装被中断，已清理半截系统盘，下次点「启动」将重新安装")
                }
                self.isInstalling = false

                if proc.terminationStatus == 0 {
                    self.status = .idle
                    self.appendLog("[QEMU 正常退出]")
                } else if self.status == .stopping {
                    // 主动停止（可能 SIGKILL 收场）不算失败
                    self.status = .idle
                    self.appendLog("[已停止]")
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

        // 安装模式：接串口驱动安装完成对话框（选 Reboot 退场），并把安装器界面投到画布
        if case .autoInstall = bootTarget {
            let driver = SerialInstallerDriver()
            driver.onOutput = { [weak self] text in
                self?.consumeInstallerOutput(text)
            }
            driver.onRebootRequested = { [weak self] in
                self?.installRebootRequested = true
                self?.appendLog("[安装] 安装完成，已选择重启（QEMU 即将退出）")
            }
            installerDriver = driver
            driver.connect(path: AppPaths.installSocketPath)
        }
    }

    /// 清洗安装器串口输出 → 画布行缓冲 + 里程碑日志
    private func consumeInstallerOutput(_ text: String) {
        var cleaned = text.replacingOccurrences(
            of: "\\x1b\\[[0-9;?]*[a-zA-Z]|\\x1b[()][A-B0]|\\x1b[>=]|\\x0f|\\x0e|\\r",
            with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: "\u{0}", with: "")
        var newLines: [String] = []
        for rawLine in cleaned.components(separatedBy: "\n") {
            let line = rawLine
                .trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "[^\\x20-\\x7e\\u4e00-\\u9fff]", with: "", options: .regularExpression)
            guard line.count >= 4, line.rangeOfCharacter(from: .letters) != nil else { continue }
            if installLines.last == line { continue } // 重绘去重
            installLines.append(line)
            newLines.append(line)
        }
        if installLines.count > 40 {
            installLines.removeFirst(installLines.count - 40)
        }
        // 里程碑日志（每个阶段只记一次）
        let milestones: [(String, String)] = [
            ("Choose Partition", "正在分区虚拟磁盘…"),
            ("Choose filesystem", "正在格式化（ext4）…"),
            ("Installing Android-x86", "正在复制系统文件（最大头，约 2-3 分钟）…"),
            ("Do you want to install boot loader", "正在安装 GRUB 引导…"),
            ("Congratulations", "安装完成！"),
        ]
        for (needle, message) in milestones where newLines.contains(where: { $0.contains(needle) })
            && !installMilestones.contains(needle) {
            installMilestones.insert(needle)
            appendLog("[安装] " + message)
        }
    }

    // MARK: - 安装辅助

    /// 用 qemu-img 创建 8G 系统盘（qcow2 稀疏分配，实际占用按需增长）
    nonisolated static func createSystemDisk(qemuPath: String, at url: URL) throws {
        let img = (qemuPath as NSString).deletingLastPathComponent + "/qemu-img"
        let p = Process()
        let tool = FileManager.default.fileExists(atPath: img) ? img : "/opt/local/bin/qemu-img"
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["create", "-f", "qcow2", url.path, "8G"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw NSError(domain: "Mango", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "创建系统盘失败（qemu-img 退出码 \(p.terminationStatus)）"])
        }
    }

    /// 从既有 boot-assets 缓存目录取内核资产（已安装后无 ISO 也能直启）
    nonisolated static func cachedBootAssets(base: URL) -> ISOBootAssets.Assets? {
        let dir = base.appendingPathComponent("boot-assets", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        for entry in entries.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            let kernel = entry.appendingPathComponent("kernel")
            let initrd = entry.appendingPathComponent("initrd.img")
            if FileManager.default.fileExists(atPath: kernel.path),
               FileManager.default.fileExists(atPath: initrd.path) {
                return ISOBootAssets.Assets(kernel: kernel, initrd: initrd)
            }
        }
        return nil
    }

    /// 优雅停止：SIGTERM，3 秒未退再 SIGKILL。
    /// ⚠️ SIGKILL 兜底必须钉死在「被停止的那个进程」上——曾经只判 self.process，
    /// 用户停止后 3 秒内再点启动，兜底会把新 QEMU 杀掉（实机踩坑：SIGKILL 异常退出）。
    func stop() {
        guard let p = process else { return }
        status = .stopping
        isInstalling = false
        installerDriver?.close_()
        installerDriver = nil
        appendLog("[发送 SIGTERM]")
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [weak self, weak p] in
            Task { @MainActor [weak self] in
                guard let self, let p else { return }
                guard self.process === p, p.isRunning else { return } // 只杀当初要停的那个
                self.appendLog("[3 秒未退出，发送 SIGKILL]")
                Darwin.kill(p.processIdentifier, SIGKILL)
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
