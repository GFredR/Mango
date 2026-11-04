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
    /// 竖屏模式（wm size 768x1024 逻辑分辨率覆盖；framebuffer 仍 1024x768，guest UI 竖排）
    @Published private(set) var isPortrait = false
    /// 中文输入法安装进行中
    @Published private(set) var imeInstalling = false
    /// M4 APK 安装：进行中（拖拽/选择安装期间为 true，按钮与拖拽禁用）
    @Published private(set) var apkInstalling = false
    /// M4 APK 安装进度（已完成数 / 总数）
    @Published private(set) var apkProgress: (done: Int, total: Int) = (0, 0)
    /// M4 APK 安装状态文案（HUD 展示；空串=无提示）
    @Published private(set) var apkStatusMessage = ""
    /// 图形后端被自动降级（virgl 不可用 → 软件渲染）；UI 据此弹说明横幅
    @Published private(set) var graphicsDegraded = false
    /// 降级说明文案（中文，UI 横幅展示）
    @Published private(set) var graphicsDegradedReason = ""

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
    private var guestConsole: GuestConsole?
    private var fileServer: LocalFileServer?
    private var qmpClient: QMPClient?
    private var lastConfig: DeviceConfig?
    private var lastISO: URL?
    /// 安装在飞标志：从启动安装到 QEMU 退出为止；用于区分「装完退出」与「装到一半被打断」
    private var installInFlight = false
    private var installRebootRequested = false
    private var installMilestones: Set<String> = []
    /// Bliss 模板路径：串口无 shell（实测），guest 命令走 adb 通道；指针走 QMP 触摸注入
    @Published private(set) var isBlissTemplate = false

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
        TouchTrace.reset()

        // virgl 需要 QEMU 构建带 egl-headless（MacPorts/部分构建没有）→ 自动回退软件渲染
        let effectiveBackend = Self.effectiveBackend(
            configured: config.graphicsBackend,
            displayHelp: Self.displayHelpOutput(qemuPath: qemu)
        )
        if effectiveBackend != config.graphicsBackend {
            graphicsDegraded = true
            graphicsDegradedReason = "本机 QEMU 不支持 virgl（缺 egl-headless 显示后端），已自动切换到软件渲染。3D 手游帧率会受限；界面与 2D 应用不受影响。"
            appendLog("⚠️ 本机 QEMU 不支持 virgl（缺 egl-headless），已自动回退软件渲染")
        } else {
            graphicsDegraded = false
            graphicsDegradedReason = ""
        }
        let effectiveConfig = DeviceConfig(cpuCores: config.cpuCores,
                                           memoryGB: config.memoryGB,
                                           graphicsBackend: effectiveBackend)

        // ── 模板盘路径（Bliss 13，MuMu 同款免安装）：优先于 ISO 流程 ──
        // 档案未解包则尝试解包（幂等：已解包直接复用，无重复校验开销）
        var templateAssets: BlissTemplate.Assets?
        do {
            templateAssets = try BlissTemplate.unpack(
                archiveURL: AppPaths.templateArchiveURL,
                into: AppPaths.templateUnpackDirectory)
            if templateAssets != nil {
                appendLog("[模板] 检测到 Bliss 13 模板盘（预装系统+中文输入法），走免安装快速路径")
            }
        } catch BlissTemplate.TemplateError.archiveNotFound {
            templateAssets = nil // 无模板档案：走经典 ISO 流程
        } catch {
            status = .failed("模板盘不可用：\(error.localizedDescription)")
            throw VMError.launchUnderlying(
                NSError(domain: "Mango", code: 4,
                        userInfo: [NSLocalizedDescriptionKey: "模板盘校验失败"])
            )
        }

        // ── 持久化编排：磁盘不存在 → 全自动安装；存在 → 从磁盘引导（数据持久化）──
        var systemDisk = diskImage ?? AppPaths.systemDiskURL
        let bootTarget: QEMUCommandBuilder.BootTarget
        var effectiveISO = isoURL
        var bootAssetsOverride: ISOBootAssets.Assets?
        isBlissTemplate = false

        if let template = templateAssets {
            // 模板模式：独立工作盘（绝不与旧 android-x86 系统盘混用——SRC 目录不同代不通配）
            systemDisk = AppPaths.blissWorkingDiskURL
            do {
                try BlissTemplate.provisionWorkingDisk(templateDisk: template.templateDisk,
                                                       workingDisk: systemDisk)
            } catch {
                status = .failed("工作盘准备失败：\(error.localizedDescription)")
                throw VMError.launchUnderlying(error)
            }
            isInstalling = false
            effectiveISO = nil
            isBlissTemplate = true
            bootTarget = .blissPersistent(srcPath: template.manifest.srcPath)
            bootAssetsOverride = ISOBootAssets.Assets(kernel: template.kernel, initrd: template.initrd)
            appendLog("[引导] 从模板工作盘启动（数据持久化；工作盘=\(systemDisk.lastPathComponent)）")
        } else if !FileManager.default.fileExists(atPath: systemDisk.path) {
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
        // 模板路径的 bootAssets 优先（kernel/initrd 随模板档案分发，用户没有 ISO）
        var bootAssets: ISOBootAssets.Assets? = bootAssetsOverride
        if bootAssets == nil, let iso = effectiveISO {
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
                                                     bootTarget: bootTarget,
                                                     serialSocketPath: AppPaths.consoleSocketPath,
                                                     qmpSocketPath: AppPaths.qmpSocketPath)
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
                self.guestConsole?.close()
                self.guestConsole = nil
                self.qmpClient?.close()
                self.qmpClient = nil
                self.fileServer?.stop()
                self.fileServer = nil
                self.isPortrait = false
                self.apkInstalling = false
                self.apkProgress = (0, 0)
                self.apkStatusMessage = ""
                self.graphicsDegraded = false
                self.graphicsDegradedReason = ""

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

        // Bliss 模板路径：接 QMP 触摸注入通道（真触摸屏设备不吃 VNC 指针）
        if isBlissTemplate {
            let qmp = QMPClient(socketPath: AppPaths.qmpSocketPath)
            qmp.onDebug = { [weak self] text in self?.appendLog(text) }
            qmpClient = qmp
        }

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
            driver.connect(path: AppPaths.consoleSocketPath)
        } else {
            // 正常模式：接 guest 命令通道（竖屏切换 / 输入法安装等都从这里走）
            let console = GuestConsole()
            guestConsole = console
            console.connect(path: AppPaths.consoleSocketPath)
        }

        // 自动清理 guest 调试残留：关掉「指针位置」开发者选项浮层（顶部灰红调试条+轨迹线）
        disablePointerLocationOverlay()
    }

    /// 启动后等 guest 引导完成，自动关闭「指针位置」开发者选项（pointer_location）。
    /// 背景：M2/M3 验证触摸注入时在 guest 里打开过该调试浮层，模板盘持久化导致
    /// 每次启动画面顶部都有灰红调试条（P/dx/dy/Xv/Yv/Pr/Size）+ 蓝色轨迹线。
    /// 幂等：settings 写入安全分区，成功一次即持久，重复执行无副作用。
    private func disablePointerLocationOverlay() {
        let port = adbHostPort
        DispatchQueue.global(qos: .utility).async {
            var booted = false
            // 最多等约 3.5 分钟（42 × 5s）：adb 可连且 sys.boot_completed=1 即就绪
            for _ in 0 ..< 42 {
                if case .success = AdbChannel.connect(port: port),
                   case .success(let out) = AdbChannel.shell(port: port, command: "getprop sys.boot_completed", timeout: 10),
                   out.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                    booted = true
                    break
                }
                Thread.sleep(forTimeInterval: 5)
            }
            guard booted else { return } // VM 已退出或 guest 起不来：静默放弃
            switch AdbChannel.shell(port: port, command: "settings put secure pointer_location 0", timeout: 20) {
            case .success:
                Task { @MainActor [weak self] in
                    self?.appendLog("[清理] 已关闭 guest「指针位置」调试浮层（顶部调试条+轨迹线不再显示）")
                }
            case .failure(let e):
                Task { @MainActor [weak self] in
                    self?.appendLog("⚠️ [清理] 关闭「指针位置」浮层失败：\(e.localizedDescription)")
                }
            }
        }
    }

    // MARK: - guest 命令功能

    /// 给 VNC 客户端安装 QMP 触摸拦截器（仅模板路径；真触摸屏设备不吃 VNC 指针事件）。
    /// buttonMask 语义：0 = 抬起，bit0 = 按下，其它 = 拖动（保持）。
    func installTouchInterceptor(on client: VNCClient) {
        guard isBlissTemplate else {
            appendLog("[触摸] 非模板路径，不装拦截器")
            TouchTrace.log("安装失败：非模板路径")
            return
        }
        guard let qmp = qmpClient else {
            appendLog("⚠️ [触摸] qmpClient 为空，拦截器未安装")
            TouchTrace.log("安装失败：qmpClient 为空")
            return
        }
        appendLog("[触摸] 拦截器已安装（QMP fd 连接中）")
        TouchTrace.log("拦截器已安装")
        client.pointerInterceptor = { [weak qmp, weak client] x, y, mask in
            guard let qmp, let client else {
                TouchTrace.log("拦截器失效：client/qmp 已释放")
                return
            }
            let size = client.framebufferSize
            let down: Bool? = mask == 0 ? false : (mask & 1 == 1 ? true : nil)
            switch down {
            case .some(let pressed):
                // down/up 是低频关键事件，全记；mask=1 时区分不了按下与拖动，
                // 是否重复 begin 由 QMPClient 按 wasDown 归一
                TouchTrace.log("\(pressed ? "down" : "up") x=\(x) y=\(y) mask=\(mask) fb=\(Int(size.width))x\(Int(size.height))")
            case .none:
                if TouchTrace.shouldLogMove() {
                    TouchTrace.log("move x=\(x) y=\(y) fb=\(Int(size.width))x\(Int(size.height))")
                }
            }
            qmp.pointerEvent(x: x, y: y, down: down,
                             fbWidth: Int(size.width), fbHeight: Int(size.height))
        }
    }

    /// 键位映射注入原语：把归一化坐标的指针事件经 QMP 发到 guest（M3.5 通用）。
    /// `down` 语义同 QMPClient.pointerEvent：true=按下、false=抬起、nil=移动（保持）。
    /// 仅模板路径可用（qmpClient 存在）；返回 false 表示通道不可用。
    @discardableResult
    func injectPointer(normalizedX: Double, normalizedY: Double,
                       down: Bool?, fbWidth: Int, fbHeight: Int) -> Bool {
        guard let qmp = qmpClient else { return false }
        qmp.pointerEvent(x: Int(normalizedX * Double(fbWidth)),
                         y: Int(normalizedY * Double(fbHeight)),
                         down: down, fbWidth: fbWidth, fbHeight: fbHeight)
        return true
    }

    /// 键位映射注入：把归一化坐标的 tap 经 QMP 发到 guest（M3，主机侧直接注入）。
    /// 仅模板路径可用（qmpClient 存在）；返回 false 表示通道不可用。
    @discardableResult
    func injectTap(normalizedX: Double, normalizedY: Double,
                   fbWidth: Int, fbHeight: Int) -> Bool {
        let okDown = injectPointer(normalizedX: normalizedX, normalizedY: normalizedY,
                                   down: true, fbWidth: fbWidth, fbHeight: fbHeight)
        let okUp = injectPointer(normalizedX: normalizedX, normalizedY: normalizedY,
                                 down: false, fbWidth: fbWidth, fbHeight: fbHeight)
        return okDown && okUp
    }

    /// 在 guest 里执行命令并记录日志（串行队列保证顺序）
    private func runGuest(_ label: String,
                          _ command: String,
                          timeout: TimeInterval = 30,
                          completion: ((Result<String, Error>) -> Void)? = nil) {
        appendLog("[命令] " + label)
        guestConsole?.run(command, timeout: timeout) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let out):
                if !out.isEmpty { self.appendLog("[guest] " + out) }
                completion?(result)
            case .failure(let error):
                self.appendLog("⚠️ [guest] \(label)：\(error.localizedDescription)")
                completion?(result)
            }
        }
    }

    /// 竖屏/横屏切换：wm size 逻辑分辨率覆盖（实机验证：Chrome 立即竖排，网页游戏可玩）
    /// Bliss 模板路径走 adb（串口无 shell）；android-x86 路径仍走串口。
    func toggleOrientation() {
        guard status == .running else {
            appendLog("⚠️ 虚拟机未运行，无法切换方向")
            return
        }
        if isBlissTemplate {
            toggleOrientationViaAdb()
            return
        }
        guard guestConsole != nil else {
            appendLog("⚠️ guest 控制台未就绪，稍候再试")
            return
        }
        isPortrait.toggle()
        let command = isPortrait ? "wm size 768x1024" : "wm size reset"
        appendLog(isPortrait ? "[方向] 切换竖屏（768x1024）" : "[方向] 切换横屏")
        runGuest(command, command, timeout: 15) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.isPortrait.toggle() // 失败回滚状态
                self.appendLog("⚠️ [方向] 切换失败：\(error.localizedDescription)——guest 控制台可能尚未就绪，稍候再试")
            case .success:
                // 回读实际生效状态，用户可在日志确认
                self.runGuest("回读分辨率", "wm size", timeout: 10)
            }
        }
    }

    /// Bliss 路径的竖屏切换：adb 通道（连接 + wm size + 回读）
    private func toggleOrientationViaAdb() {
        isPortrait.toggle()
        let command = isPortrait ? "wm size 768x1024" : "wm size reset"
        appendLog(isPortrait ? "[方向] 切换竖屏（768x1024，adb）" : "[方向] 切换横屏（adb）")
        DispatchQueue.global().async { [weak self] in
            guard let self else { return }
            guard case .success = AdbChannel.connect(port: self.adbHostPort) else {
                Task { @MainActor [weak self] in
                    self?.isPortrait.toggle()
                    self?.appendLog("⚠️ [方向] adb 连接失败——guest 可能还在启动，稍候再试")
                }
                return
            }
            switch AdbChannel.shell(port: self.adbHostPort, command: command, timeout: 20) {
            case .failure(let error):
                Task { @MainActor [weak self] in
                    self?.isPortrait.toggle() // 失败回滚
                    self?.appendLog("⚠️ [方向] 切换失败：\(error.localizedDescription)")
                }
            case .success:
                Task { @MainActor [weak self] in
                    self?.appendLog("[方向] 已切换")
                }
            }
        }
    }

    // MARK: - 中文输入法（Trime/同文，开源，GitHub Release 直供）

    /// Trime release asset 的 API 端点（github.com 网页走不通，api asset 大文件通道实测可用）
    private static let trimeAssetURL = URL(string:
        "https://api.github.com/repos/osfans/trime/releases/assets/539561216")!

    /// 下载中文输入法 → 本地 HTTP 服务 → guest wget（NAT 10.0.2.2）→ pm install → ime 启用。
    /// 全流程已在实验环境端到端验证。
    func installChineseIME() {
        if isBlissTemplate {
            appendLog("[输入法] 模板盘已预装 Trime 并设为默认输入法，无需安装")
            return
        }
        guard status == .running, guestConsole != nil else {
            appendLog("⚠️ 虚拟机未运行，无法安装输入法")
            return
        }
        guard !imeInstalling else { return }
        imeInstalling = true

        func finish(_ message: String) {
            appendLog(message)
            fileServer?.stop()
            fileServer = nil
            imeInstalling = false
        }

        // ① APK：有缓存直接用，没有就从 GitHub 下载
        let apkURL = AppPaths.imeApkURL
        if FileManager.default.fileExists(atPath: apkURL.path),
           Self.looksLikeApk(at: apkURL) {
            appendLog("[输入法] 使用缓存的 Trime APK")
            serveAndInstall(apkURL: apkURL,
                            onFinish: finish)
        } else {
            appendLog("[输入法] 正在下载 Trime（同文输入法，约 9MB，GitHub）…")
            var request = URLRequest(url: Self.trimeAssetURL)
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 300
            URLSession.shared.downloadTask(with: request) { [weak self] location, response, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard let location, error == nil,
                          (response as? HTTPURLResponse)?.statusCode == 200 else {
                        finish("⚠️ [输入法] APK 下载失败：\(error?.localizedDescription ?? "HTTP 异常")")
                        return
                    }
                    do {
                        try? FileManager.default.removeItem(at: apkURL)
                        try FileManager.default.moveItem(at: location, to: apkURL)
                    } catch {
                        finish("⚠️ [输入法] APK 落盘失败：\(error.localizedDescription)")
                        return
                    }
                    guard Self.looksLikeApk(at: apkURL) else {
                        finish("⚠️ [输入法] 下载内容不是有效 APK")
                        return
                    }
                    self.appendLog("[输入法] APK 下载完成，开始安装…")
                    self.serveAndInstall(apkURL: apkURL, onFinish: finish)
                }
            }.resume()
        }
    }

    /// ② 起本地 HTTP 服务 + guest 侧 wget/install/ime 全流程（命令串行链）
    private func serveAndInstall(apkURL: URL,
                                 onFinish: @escaping (String) -> Void) {
        let server = LocalFileServer()
        do {
            try server.start(fileURL: apkURL)
        } catch {
            onFinish("⚠️ [输入法] 本地 HTTP 服务启动失败：\(error.localizedDescription)")
            return
        }
        fileServer = server
        appendLog("[输入法] 正在把 APK 传进 guest（NAT）…")
        runGuest("wget 传输 APK",
                 "cd /data/local/tmp && wget -q -O trime.apk http://10.0.2.2:\(server.port)/trime.apk && ls -la trime.apk",
                 timeout: 120) { [weak self] result in
            guard case .success = result else { return }
            self?.appendLog("[输入法] 正在安装（pm install，约 10-30 秒）…")
            self?.runGuest("pm install",
                           "pm install -r /data/local/tmp/trime.apk",
                           timeout: 120) { [weak self] result in
                guard case .success = result else { return }
                self?.pollAndSelectIME(retriesLeft: 10, onFinish: onFinish)
            }
        }
    }

    /// ③ 等 IMMS 注册完（实测安装后需要几秒才出现在 ime list -a），再启用+设为默认
    private func pollAndSelectIME(retriesLeft: Int, onFinish: @escaping (String) -> Void) {
        guard retriesLeft > 0 else {
            onFinish("⚠️ [输入法] 安装后未能注册到系统（ime list 超时），可在 guest 设置里手动选择")
            return
        }
        guestConsole?.run("ime list -a", timeout: 15) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure:
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    self?.pollAndSelectIME(retriesLeft: retriesLeft - 1, onFinish: onFinish)
                }
            case .success(let out):
                guard let imeID = GuestConsole.extractTrimeId(from: out) else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                        self?.pollAndSelectIME(retriesLeft: retriesLeft - 1, onFinish: onFinish)
                    }
                    return
                }
                self.runGuest("启用输入法", "ime enable \(imeID)", timeout: 20) { [weak self] _ in
                    self?.runGuest("设为默认输入法", "ime set \(imeID)", timeout: 20) { [weak self] _ in
                        self?.imeInstalling = false
                        onFinish("✅ [输入法] 中文输入法（Trime）已安装并启用——点击输入框即可切换使用")
                    }
                }
            }
        }
    }

    /// APK 有效性粗判：PK zip 魔数 + 体量合理
    nonisolated static func looksLikeApk(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 2), magic == Data([0x50, 0x4B]) else { return false }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int else { return false }
        return size > 1_000_000 && size < 100_000_000
    }

    // MARK: - APK 安装（M4）：拖拽 / 选择 → adb install -r

    /// 从拖放/选择得到的 URL 列表中筛出 .apk（纯函数，可单测）。
    /// 仅按扩展名过滤——真正的有效性（魔数/体量）在安装前由 `looksLikeApk` 把关。
    nonisolated static func extractApkURLs(from urls: [URL]) -> [URL] {
        urls.filter { $0.pathExtension.lowercased() == "apk" }
    }

    /// 安装一组 APK（拖拽/文件选择入口）。
    /// 流程：扩展名过滤 → 逐文件 `looksLikeApk` 把关 → 后台队列连 adb → 顺序 `adb install -r`
    /// → 实时进度/结果经 @Published 暴露给 UI。`adbHostPort` 为 0（未运行）时直接报错。
    func installApk(_ urls: [URL]) {
        let apks = Self.extractApkURLs(from: urls)
        guard !apks.isEmpty else {
            appendLog("⚠️ [APK] 没有可安装的 .apk 文件")
            apkStatusMessage = "未识别到 .apk 文件"
            return
        }
        guard status == .running else {
            apkStatusMessage = "虚拟机未运行，无法安装 APK"
            appendLog("⚠️ [APK] 虚拟机未运行，已取消安装")
            return
        }
        guard !apkInstalling else { return }

        apkInstalling = true
        apkProgress = (0, apks.count)
        apkStatusMessage = "正在准备安装（\(apks.count) 个 APK）…"

        DispatchQueue.global().async { [weak self] in
            guard let self else { return }
            guard case .success = AdbChannel.connect(port: self.adbHostPort) else {
                Task { @MainActor [weak self] in
                    self?.finishApk(message: "⚠️ adb 连接失败（guest 可能还在启动，稍候再试）", ok: false)
                }
                return
            }
            // 有效 APK 把关：剔除非 apk（如误拖入的 zip/doc）
            let valid = apks.filter { Self.looksLikeApk(at: $0) }
            guard !valid.isEmpty else {
                Task { @MainActor [weak self] in
                    self?.finishApk(message: "⚠️ 拖入的文件不是有效的 APK", ok: false)
                }
                return
            }
            var failed: [(String, String)] = []
            for (index, apk) in valid.enumerated() {
                let name = apk.lastPathComponent
                Task { @MainActor [weak self] in
                    self?.apkStatusMessage = "正在安装 \(name)（\(index + 1)/\(valid.count)）…"
                }
                switch AdbChannel.install(apkPath: apk.path, port: self.adbHostPort) {
                case .failure(let error):
                    failed.append((name, error.localizedDescription))
                case .success(let output):
                    if output.contains("Success") || output.contains("成功") {
                        // 安装成功，继续下一个
                    } else {
                        failed.append((name, output.isEmpty ? "未知失败" : output))
                    }
                }
                Task { @MainActor [weak self] in
                    self?.apkProgress = (index + 1, valid.count)
                }
            }
            let summary: String
            if failed.isEmpty {
                summary = "✅ 已安装 \(valid.count) 个 APK"
            } else {
                let detail = failed.map { "\($0): \($1)" }.joined(separator: "；")
                summary = "⚠️ \(valid.count - failed.count)/\(valid.count) 成功；失败：\(detail)"
            }
            Task { @MainActor [weak self] in
                self?.finishApk(message: summary, ok: failed.isEmpty)
            }
        }
    }

    /// 收尾：复位安装态 + 写日志 + 设置 HUD 文案（HUD 由 UI 侧定时淡出）
    private func finishApk(message: String, ok: Bool) {
        apkInstalling = false
        apkStatusMessage = message
        appendLog("[APK] \(message)")
        // 若全部失败，保留进度为 (0,total) 让用户看清失败；否则清零
        if !ok, apkProgress.done == 0 {
            // 保持当前进度（可能部分成功）
        } else if ok {
            apkProgress = (0, 0)
        }
        // 结果文案 6 秒后自动淡出（仅在不处于安装中时）
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, !self.apkInstalling else { return }
            self.apkStatusMessage = ""
            self.apkProgress = (0, 0)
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
        apkInstalling = false
        apkStatusMessage = ""
        apkProgress = (0, 0)
        installerDriver?.close_()
        installerDriver = nil
        qmpClient?.close()
        qmpClient = nil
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
