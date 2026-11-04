import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 模拟器页：状态栏 + 画布 + 日志 + 控制条。
/// M2 阶段 QEMU 用 cocoa display 独立开窗；M3+ 把画面内嵌进画布。
struct EmulatorView: View {
    /// 由 MainWindowView 持有并注入（@StateObject 在窗口级）：
    /// 本视图随侧边栏切换销毁重建，VM 所有权不能挂在视图生命周期上。
    @ObservedObject var vm: VMProcessManager
    @StateObject private var images = ImageManager()
    @StateObject private var fetcher = ImageFetcher()

    @AppStorage("device.cpuCores") private var cpuCores = min(8, ProcessInfo.processInfo.activeProcessorCount)
    @AppStorage("device.memoryGB") private var memoryGB = 8
    @AppStorage("device.graphicsBackend") private var graphicsBackend = DeviceConfig.GraphicsBackend.virgl

    @State private var selectedImageID: URL?
    @State private var showLogs = false
    @State private var lastError: String?
    @State private var showingError = false
    @State private var vncClient: VNCClient?
    /// FPS 浮层显示的实时帧率（来自 VNCClient.onFrameRate）
    @State private var fps: Double = 0
    /// 降级说明横幅是否已被用户关闭（重新判定降级时复位）
    @State private var dismissedDegradedWarning = false
    /// 上手提示横幅（键位映射引导）会话内可关闭
    @State private var dismissedMappingHint = false
    @AppStorage("ui.showFps") private var showFps = false
    /// 模板盘是否解包就绪（就绪则状态栏显示"内置模板"徽标而非 ISO 选择器）
    @State private var templateReady = false
    /// 窗口是否处于 macOS 全屏（全屏时画面拉伸铺满去黑边）
    @State private var isFullScreen = false
    /// M3 键位映射：档案仓库 / 编辑器开关 / 待取点绑定下标
    @StateObject private var mappingStore = MappingStore()
    @StateObject private var mappingController = KeyMappingController()
    @State private var isMappingEditing = false
    /// 待取点的 tap 绑定下标（非 nil = 画布处于取点模式）
    @State private var pendingPickIndex: Int?
    /// 待取点的摇杆中心 UUID（非 nil = 画布处于摇杆中心点取点模式）
    @State private var pendingJoystickID: UUID?
    /// M6/M3.5 前台应用轮询定时器（按前台包名自动切换映射档案；nil=未运行）
    @State private var fgTimer: DispatchSourceTimer?
    /// M4 APK 安装：拖拽悬停高亮
    @State private var isDropTarget = false
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // 全屏 = 纯净画面：只留 canvas，藏掉状态栏/控制条/日志（四向无边框）。
        // 退出全屏兜底：Esc（keyDown 已特判放行给系统）+ 顶部唤出系统菜单栏的绿按钮。
        VStack(spacing: 0) {
            if !isFullScreen {
                if !vm.qemuAvailable {
                    qemuMissingBanner
                    Divider()
                }
                statusBar
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                Divider()
            }
            canvas
                .overlay(alignment: .top) {
                    VStack(spacing: 0) {
                        apkInstallHud
                        if vm.graphicsDegraded, !dismissedDegradedWarning {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.yellow)
                                Text(vm.graphicsDegradedReason)
                                    .font(.caption)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button {
                                    dismissedDegradedWarning = true
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(10)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .padding(.top, 16)
                            .padding(.horizontal, 16)
                        }
                        if shouldShowMappingHint {
                            mappingHintBanner
                        }
                    }
                }
                .overlay {
                    if isDropTarget {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(.blue, lineWidth: 3)
                            .padding(8)
                            .allowsHitTesting(false)
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in
                    var urls: [URL] = []
                    let group = DispatchGroup()
                    for provider in providers {
                        group.enter()
                        provider.loadObject(ofClass: URL.self) { url, _ in
                            if let url = url { urls.append(url) }
                            group.leave()
                        }
                    }
                    group.notify(queue: .main) {
                        guard !urls.isEmpty else { return }
                        vm.installApk(urls)
                    }
                    return true
                }
            if !isFullScreen {
                if showLogs {
                    Divider()
                    logPane
                        .frame(height: 150)
                }
                Divider()
                controlBar
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .onAppear {
            vm.refreshQemu()
            images.reload()
            templateReady = BlissTemplate.isReady(unpackDirectory: AppPaths.templateUnpackDirectory)
            if selectedImageID == nil {
                selectedImageID = images.images.first?.url
            }
            // 切标签回来：视图重建但 VM 仍在运行 → 立即重连画面
            // （onChange(of: vm.status) 只在状态变化时触发，重建后不会再来一次）
            if case .running = vm.status, vncClient == nil {
                reconnectVNC()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in
            isFullScreen = false
        }
        .onChange(of: vm.graphicsDegraded) { _, _ in
            dismissedDegradedWarning = false
        }
        .onChange(of: vm.status) { _, newStatus in
            // 模板解包发生在 start() 内，状态变化后重算徽标
            templateReady = BlissTemplate.isReady(unpackDirectory: AppPaths.templateUnpackDirectory)
            switch newStatus {
            case .running:
                vm.log("[VNC] 状态=运行中，准备连接端口 \(vm.vncHostPort)")
                if vncClient == nil {
                    reconnectVNC()
                }
                refreshForegroundWatcher()
        case .idle, .failed:
            vncClient?.disconnect()
            vncClient = nil
            mappingController.reset()
            stopForegroundWatcher()
            default:
                break
            }
        }
        // 看门狗：运行中但 8 秒仍未进入帧循环 → 强制重建连接（自愈，无论卡在哪一层）
        .task(id: vm.status) {
            guard case .running = vm.status else { return }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, case .running = vm.status else { return }
            if vncClient?.phase != .updates {
                vm.log("[VNC] 8 秒未进入帧循环，强制重连")
                vncClient?.disconnect()
                reconnectVNC()
            }
        }
        .onChange(of: fetcher.state) { _, newState in
            if newState == .finished {
                images.reload()
                if let url = images.images
                    .first(where: { $0.name == ImageCatalog.androidX86_9_0_r2.name })?.url {
                    selectedImageID = url
                }
                fetcher.reset()
            }
        }
        .onChange(of: mappingStore.profiles) { _, _ in syncMapping(); refreshForegroundWatcher() }
        .onChange(of: mappingStore.activeProfileID) { _, _ in syncMapping() }
        .onChange(of: mappingStore.mappingEnabled) { _, _ in syncMapping() }
        .onDisappear { stopForegroundWatcher() }
        .alert("虚拟机操作失败",
               isPresented: $showingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(lastError ?? "")
        }
    }

    /// 新建 VNC 客户端并连接（视图重建回来 / 状态转运行中 / 看门狗强制重连共用）
    private func reconnectVNC() {
        let client = VNCClient()
        client.onError = { [weak vm] message in
            vm?.log("[VNC] " + message)
        }
        client.debugLog = { [weak vm] message in
            vm?.log("[VNC] " + message)
        }
        vncClient = client
        vm.installTouchInterceptor(on: client)
        client.onFrameRate = { [self] value in self.fps = value }
        client.connect(port: vm.vncHostPort)
        // M3.5：把注入通道接到映射控制器（经 QMP，Bliss 模板路径专用）
        mappingController.sendPointer = { [weak vm, weak client] nx, ny, down in
            guard let vm, let client else { return }
            let size = client.framebufferSize
            vm.injectPointer(normalizedX: nx, normalizedY: ny, down: down,
                            fbWidth: Int(size.width), fbHeight: Int(size.height))
        }
        syncMapping()
    }

    /// 把激活档案的绑定推送到映射控制器（档案切换/编辑后调用）
    private func syncMapping() {
        guard mappingStore.mappingEnabled,
              let id = mappingStore.activeProfileID,
              let profile = mappingStore.profiles.first(where: { $0.id == id }) else {
            mappingController.setProfile(bindings: [], joysticks: [])
            return
        }
        mappingController.setProfile(bindings: profile.bindings,
                                    joysticks: profile.joystickBindings)
    }

    // MARK: - 前台应用轮询（按应用自动切换映射档案）

    /// 是否需要轮询前台应用：仅当存在「绑定到具体应用」的档案。
    /// 否则全局默认档案已覆盖全部场景，轮询只是无谓地每 3s 跑一次 adb dumpsys。
    private var needsForegroundPolling: Bool {
        mappingStore.profiles.contains { $0.packageBound != nil }
    }

    /// 按当前状态启停前台轮询：避免无绑定档案 / 未运行时仍空转轮询。
    /// VM 未运行直接停；运行时按是否有绑定档案决定启停。
    private func refreshForegroundWatcher() {
        guard vm.status == .running else { stopForegroundWatcher(); return }
        if needsForegroundPolling {
            startForegroundWatcher()
        } else {
            stopForegroundWatcher()
        }
    }

    /// 启动前台应用轮询：默认每 3s 经 adb 取前台包名，解析应激活档案并切换。
    /// 稳态下不再每次重连 adb（foregroundPackageAutoConnect 仅在查询失败时连一次）；
    /// 后台队列直接跑（去掉原 main→global 双层嵌套），adb 阻塞期间定时器顺延而非堆积。
    private func startForegroundWatcher() {
        guard fgTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 3.0, repeating: 3.0)
        timer.setEventHandler { [weak vm, weak mappingStore] in
            guard let vm, let store = mappingStore,
                  store.mappingEnabled, vm.status == .running, vm.adbHostPort != 0 else { return }
            let port = vm.adbHostPort
            switch AdbChannel.foregroundPackageAutoConnect(port: port) {
            case .success(let pkg):
                DispatchQueue.main.async {
                    guard let store = mappingStore, store.mappingEnabled else { return }
                    let target = store.profileID(forForegroundPackage: pkg)
                    if store.activeProfileID != target {
                        store.activeProfileID = target
                    }
                }
            case .failure:
                break // adb 不可达：保留当前档案，下一轮再试
            }
        }
        timer.resume()
        fgTimer = timer
    }

    private func stopForegroundWatcher() {
        fgTimer?.cancel()
        fgTimer = nil
    }

    // MARK: - 状态栏

    private var statusBar: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(statusText)
                .font(.callout)
                .monospacedDigit()
            if case .failed(let message) = vm.status {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer()

            if templateReady {
                // 模板模式：启动固定走内置模板盘（MuMu 同款免安装），
                // ISO 选择器在此无意义且误导（看起来像"默认选了第一个镜像"）
                Label("内置模板 · 免安装", systemImage: "sparkles")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help("已检测到预装模板盘，启动固定使用模板；导入的镜像仅作备用")
            } else {
                Picker("引导介质", selection: $selectedImageID) {
                    if images.images.isEmpty {
                        Text("未选择镜像").tag(URL?.none)
                    }
                    ForEach(images.images) { image in
                        Text(image.name).tag(image.url as URL?)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 300)
            }

            Button {
                pickImage()
            } label: {
                Image(systemName: "plus.circle")
            }
            .buttonStyle(.bordered)
            .help("导入 .iso / .img 镜像")

            Button(vm.status == .running ? "停止" : "启动") {
                toggleVM()
            }
            .buttonStyle(.borderedProminent)
            .tint(vm.status == .running ? .red : .green)
            .disabled(vm.status == .starting || vm.status == .stopping)

            Button(showLogs ? "隐藏日志" : "日志") {
                showLogs.toggle()
            }
            .buttonStyle(.bordered)
        }
    }

    // MARK: - 画布

    private var canvas: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(0.9))
            if vm.status == .running, vm.isInstalling {
                // 安装器界面画在串口上（VNC 只有 SeaBIOS 静态画面），直接把串口文本投上画布
                installConsole
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(8)
            } else if vm.status == .running, let client = vncClient {
                canvasContent(client: client)
                    .clipShape(RoundedRectangle(cornerRadius: isFullScreen ? 0 : 12, style: .continuous))
                    .padding(isFullScreen ? 0 : 8)
            } else if case .downloading(let fraction) = fetcher.state {
                downloadPane(fraction: fraction)
            } else if images.images.isEmpty {
                bootstrapPane
            } else {
                idlePane
            }
        }
        .padding(isFullScreen ? 0 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 画布内容：VNC 画面 + 键位映射取点横幅 + 绑定点可视化
    @ViewBuilder
    private func canvasContent(client: VNCClient) -> some View {
        GeometryReader { geo in
            ZStack {
                VNCContainerView(client: client,
                                 isPortrait: vm.isPortrait,
                                 stretchToFill: isFullScreen,
                                 externalKeyDown: handleKeyDown,
                                 externalKeyUp: handleKeyUp,
                                 // 取点模式才启用 onGuestTap：否则置 nil，正常触控（含上滑解锁）必须落到 guest
                                 onGuestTap: (pendingPickIndex != nil || pendingJoystickID != nil) ? handleGuestTap : nil)

                // 取点模式横幅
                if pendingPickIndex != nil {
                    VStack {
                        Text("点击画布选择目标位置 · Esc 取消")
                            .font(.callout)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.thinMaterial, in: Capsule())
                            .padding(.top, 12)
                        Spacer()
                    }
                }

                // 映射编辑时可视化绑定 tap 点
                if isMappingEditing, let id = mappingStore.activeProfileID,
                   let profile = mappingStore.profiles.first(where: { $0.id == id }) {
                    ForEach(profile.bindings.indices, id: \.self) { idx in
                        if case .tap(let x, let y) = profile.bindings[idx].target,
                           case .keyCode(let code) = profile.bindings[idx].source {
                            VStack(spacing: 2) {
                                Text(KeyNames.label(for: code))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.orange.opacity(0.9), in: Capsule())
                                Circle()
                                    .stroke(.orange, lineWidth: 2)
                                    .frame(width: 26, height: 26)
                            }
                            .position(x: geo.size.width * CGFloat(x),
                                      y: geo.size.height * CGFloat(y))
                            .allowsHitTesting(false)
                        }
                    }
                }

                // 摇杆可视化：常驻显示。空闲时淡显（看得到中心在哪），推动时高亮 + 方向线
                if let id = mappingStore.activeProfileID,
                   let profile = mappingStore.profiles.first(where: { $0.id == id }),
                   !profile.joystickBindings.isEmpty {
                    ForEach(profile.joystickBindings) { jb in
                        JoystickOverlay(binding: jb,
                                        vector: mappingController.joystickVectors[jb.id],
                                        geometry: geo)
                    }
                }

                // FPS 浮层（运行中且开启时显示，右上角叠加）
                if showFps, vm.status == .running {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text("FPS \(Int(fps))")
                                .font(.system(size: 12, design: .monospaced).weight(.semibold))
                                .padding(6)
                                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .foregroundStyle(.green)
                                .padding(10)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .sheet(isPresented: $isMappingEditing) {
            MappingEditorView(store: mappingStore,
                             vm: vm,
                             onRequestPick: { bindingIndex in
                                 pendingPickIndex = bindingIndex
                                 isMappingEditing = false // 关编辑器，进画布取点
                             },
                             onRequestJoystickPick: { jid in
                                 pendingJoystickID = jid
                                 isMappingEditing = false // 关编辑器，进画布取中心点
                             })
        }
    }

    /// 键位映射拦截：命中激活档案绑定 → QMP 注入（tap/swipe/joystick）；
    /// 取点模式下吞掉所有键（Esc 取消）。
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        if pendingPickIndex != nil || pendingJoystickID != nil {
            if event.keyCode == 53 { pendingPickIndex = nil; pendingJoystickID = nil }
            return true
        }
        return mappingController.handleKeyDown(Int(event.keyCode))
    }

    /// 键位映射 keyUp 拦截：摇杆方向键松开时收回偏移
    private func handleKeyUp(_ event: NSEvent) -> Bool {
        return mappingController.handleKeyUp(Int(event.keyCode))
    }

    /// 取点回调：把 guest 归一化坐标写回（tap 绑定中心点 / 摇杆中心点），重开编辑器
    private func handleGuestTap(_ nx: Double, _ ny: Double) {
        defer { pendingPickIndex = nil; pendingJoystickID = nil }
        guard let id = mappingStore.activeProfileID,
              var profile = mappingStore.profiles.first(where: { $0.id == id }) else { return }
        if let jid = pendingJoystickID,
           let idx = profile.joystickBindings.firstIndex(where: { $0.id == jid }) {
            profile.joystickBindings[idx].cx = nx
            profile.joystickBindings[idx].cy = ny
            mappingStore.upsertProfile(profile)
            isMappingEditing = true
            return
        }
        guard let idx = pendingPickIndex, idx < profile.bindings.count else { return }
        profile.bindings[idx].target = .tap(x: nx, y: ny)
        mappingStore.upsertProfile(profile)
        isMappingEditing = true
    }

    // MARK: - 键位映射上手提示

    /// 是否显示上手提示横幅：映射开启 + 运行中 + 存在「含摇杆但未绑定到具体应用」的档案
    /// （即摇杆全局生效、用户很可能还没取点/绑定），且本次会话未被关闭。
    private var shouldShowMappingHint: Bool {
        guard !dismissedMappingHint,
              mappingStore.mappingEnabled,
              vm.status == .running else { return false }
        return mappingStore.profiles.contains {
            !$0.joystickBindings.isEmpty && $0.packageBound == nil
        }
    }

    private var mappingHintBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lightbulb.fill")
                .foregroundStyle(.yellow)
            Text("键位映射已开启：按 W/A/S/D 推动虚拟摇杆。第一次用？打开「键位映射」，给摇杆取个中心点（放到游戏里的摇杆上）；需要只在某个游戏里用摇杆，就绑上那个应用。")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                dismissedMappingHint = true
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.top, 16)
        .padding(.horizontal, 16)
    }

    /// APK 安装状态 HUD：安装进行中显示进度；完成后显示结果（6 秒后由 VM 自动清除文案）
    private var apkInstallHud: some View {
        Group {
            if vm.apkInstalling || !vm.apkStatusMessage.isEmpty {
                VStack(spacing: 8) {
                    if vm.apkInstalling {
                        ProgressView(value: Double(vm.apkProgress.done),
                                     total: Double(max(1, vm.apkProgress.total)))
                            .frame(width: 220)
                        Text("安装中 \(vm.apkProgress.done)/\(vm.apkProgress.total)")
                            .font(.caption)
                            .monospacedDigit()
                    }
                    Text(vm.apkStatusMessage)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                }
                .padding(14)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.top, 16)
            }
        }
    }

    /// 安装进度界面：安装器串口文本实时滚动
    private var installConsole: some View {
        ScrollView {
            Text(vm.installLines.joined(separator: "\n"))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color.green)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .background(Color.black.opacity(0.85))
    }

    /// 开箱即用：没有任何镜像时给一键获取入口；模板就绪则只提示点启动
    private var bootstrapPane: some View {
        VStack(spacing: 14) {
            Image(systemName: "power")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("虚拟机未启动")
                .font(.headline)
                .foregroundStyle(.secondary)
            if templateReady {
                Label("已内置模板盘，点击右上角「启动」即可", systemImage: "checkmark.seal.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("免下载、免安装，直接进入 Android 13 桌面。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                Button {
                    fetcher.fetch(ImageCatalog.androidX86_9_0_r2)
                } label: {
                    Label("一键获取 Android-x86 镜像（约 921 MB）",
                          systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Text("自动下载官方 Android-x86 9.0 正式版，下载完点「启动」即可。\n也可以点 + 导入本地 .iso / .img。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(24)
    }

    private func downloadPane(fraction: Double) -> some View {
        VStack(spacing: 14) {
            ProgressView(value: fraction)
                .frame(maxWidth: 320)
            Text("正在下载 Android-x86 镜像… \(Int(fraction * 100))%")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Button("取消下载") {
                fetcher.cancel()
            }
            .buttonStyle(.bordered)
        }
        .padding(24)
    }

    private var idlePane: some View {
        VStack(spacing: 10) {
            Image(systemName: vm.status == .running ? "display" : "power")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text(canvasTitle)
                .font(.headline)
                .foregroundStyle(.secondary)
            Text(canvasSubtitle)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
    }

    private var canvasTitle: String {
        switch vm.status {
        case .running: return vm.isInstalling ? "正在安装 Android 系统…" : "Android-x86 运行中"
        case .starting: return "正在启动…"
        case .stopping: return "正在停止…"
        case .failed: return "启动失败"
        case .idle: return "虚拟机未启动"
        }
    }

    private var canvasSubtitle: String {
        if vm.status == .running {
            if vm.isInstalling {
                return "首次启动正在把系统安装到虚拟磁盘（一次性，约 3-5 分钟）。\n完成后会自动重启进入系统，之后数据会一直保留。"
            }
            return "画面经 VNC 实时内嵌（端口动态分配）。鼠标=触摸，键盘=实体按键。\n键位映射已支持：点按 / 滑动 / 虚拟摇杆（WASD 连续偏移）。\n拖入 .apk 文件即可安装应用。"
        }
        return "选择引导介质后点「启动」。\n没有镜像？在「浏览器」页签下载 ISO，或点 + 导入本地文件。"
    }

    // MARK: - 日志

    private var logPane: some View {
        ScrollView {
            Text(vm.logLines.suffix(120).joined(separator: "\n"))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Color.green)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
        .background(Color.black.opacity(0.8))
    }

    // MARK: - 控制条

    private var controlBar: some View {
        HStack(spacing: 14) {
            Button {
                vm.toggleOrientation()
            } label: {
                Label(vm.isPortrait ? "切换横屏" : "切换竖屏",
                      systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(vm.status != .running)

            Button {
                vm.installChineseIME()
            } label: {
                Label("中文输入法", systemImage: "globe")
            }
            .disabled(vm.status != .running || vm.imeInstalling)

            Button {
                pickApk()
            } label: {
                Label("安装 APK", systemImage: "square.and.arrow.down")
            }
            .disabled(vm.status != .running || vm.apkInstalling)
            .help(vm.status == .running ? "选择 .apk 安装，或把文件拖到画布上" : "虚拟机运行中才能安装 APK")

            mappingButton

            Spacer()

            Text("\(cpuCores) 核 · \(memoryGB) GB · \(backendLabel)")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                openSettings()
            } label: {
                Image(systemName: "gearshape")
            }
        }
    }

    @ViewBuilder
    private var mappingButton: some View {
        if isMappingEditing {
            Button {
                isMappingEditing.toggle()
            } label: {
                Label("键位映射", systemImage: "keyboard")
            }
            .buttonStyle(.borderedProminent)
        } else {
            Button {
                isMappingEditing.toggle()
            } label: {
                Label("键位映射", systemImage: "keyboard")
            }
            .buttonStyle(.bordered)
            .disabled(vm.status != .running)
            .help(vm.status == .running ? "编辑键位映射" : "虚拟机运行中才能编辑键位映射")
        }
    }

    private var backendLabel: String {
        // 显示实际生效的后端：virgl 被自动降级时如实显示「软渲染」，
        // 避免出现「状态栏写着 virgl、横幅却说已切软件渲染」的矛盾。
        if vm.graphicsDegraded { return "软渲染" }
        switch graphicsBackend {
        case .virgl: return "virgl"
        case .swiftShader: return "软件渲染"
        }
    }

    // MARK: - 缺 QEMU 提示

    private var qemuMissingBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text("未检测到 QEMU，请安装后重启本应用：")
                .font(.callout)
            Text("brew install qemu")
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.15))
                .cornerRadius(4)
            Button("复制") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("brew install qemu", forType: .string)
            }
            .buttonStyle(.bordered)
            Spacer()
        }
        .overlay(alignment: .bottom) {
            Text("Intel Mac 无 brew 预编译包时，推荐安装 UTM.app（自带 QEMU，重启本应用自动识别；也可在设置里手动指定路径）")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(y: 14)
        }
        .padding(.bottom, 14)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.yellow.opacity(0.12))
    }

    // MARK: - 动作

    private var selectedImage: ImageEntry? {
        images.images.first { $0.url == selectedImageID }
    }

    private var statusText: String {
        switch vm.status {
        case .idle: return "未启动"
        case .starting: return "启动中…"
        case .running: return vm.isInstalling ? "安装系统中（一次性）…" : "运行中"
        case .stopping: return "正在停止…"
        case .failed: return "失败"
        }
    }

    private var statusColor: Color {
        switch vm.status {
        case .idle: return .gray
        case .starting, .stopping: return .orange
        case .running: return .green
        case .failed: return .red
        }
    }

    private func toggleVM() {
        if vm.status == .running {
            vm.stop()
            return
        }
        // 模板盘就绪 → 免安装直接启动（ISO 可选；VMProcessManager 内部模板优先）
        if BlissTemplate.isReady(unpackDirectory: AppPaths.templateUnpackDirectory) {
            do {
                try vm.start(
                    config: DeviceConfig(cpuCores: cpuCores,
                                         memoryGB: memoryGB,
                                         graphicsBackend: graphicsBackend),
                    isoURL: selectedImage?.url
                )
            } catch {
                showError(error.localizedDescription)
            }
            return
        }
        // 没有引导介质时不报错，直接带用户走导入流程
        guard let image = selectedImage else {
            pickImage()
            return
        }
        do {
            try vm.start(
                config: DeviceConfig(cpuCores: cpuCores,
                                     memoryGB: memoryGB,
                                     graphicsBackend: graphicsBackend),
                isoURL: image.url
            )
        } catch {
            showError(error.localizedDescription)
        }
    }

    /// M4：选择 .apk 安装（支持多选批量）
    private func pickApk() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "选择要安装的 APK（可多选）"
        panel.allowedContentTypes = [UTType(filenameExtension: "apk")].compactMap { $0 }
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        vm.installApk(panel.urls)
    }

    private func pickImage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "选择 Android-x86 / BlissOS 镜像（.iso / .img）"
        panel.allowedContentTypes = [
            UTType(filenameExtension: "iso"),
            UTType(filenameExtension: "img")
        ].compactMap { $0 }

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let destination = try images.importImage(from: url)
            selectedImageID = destination
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func showError(_ message: String) {
        lastError = message
        showingError = true
    }
}
