import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// GBA tab 的视图模型（@MainActor，挂窗口级，切侧边栏重建也不丢核心状态）。
@MainActor
final class GBAViewModel: ObservableObject {
    let core: GBACore
    @Published var romURL: URL?
    @Published var running = false
    @Published var errorMessage: String?
    /// 已载入的 ROM 列表（单文件或目录扫描结果）
    @Published var romList: [URL] = []

    /// 最近游玩 / 收藏（落盘持久化）
    let history = GBAHistoryStore()
    /// 设置（存档 JSON）
    @Published var settings: GBASettings = .load()
    /// 上次截图落盘路径（UI 提示用）
    @Published var lastScreenshot: URL?

    private var pressedKeys: Set<GBAKey> = []
    private var slotStore = GBASaveSlotStore()
    private var monitor: Any?

    init() {
        self.core = GBACoreFactory.make()
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    // MARK: - ROM 载入

    func load(_ url: URL) {
        guard core.load(rom: url) else {
            errorMessage = "无法加载：仅支持 .gba 文件"
            return
        }
        romURL = url
        running = true
        errorMessage = nil
        lastScreenshot = nil
        history.addRecent(url)
        loadBatteryIfPresent(for: url)
    }

    func openROMFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "gba")].compactMap { $0 }
        panel.message = "选择 GBA ROM（.gba）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !romList.contains(url) { romList.append(url) }
        load(url)
    }

    func openROMDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择一个存放 .gba 的目录"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let found = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))
            .map { $0.filter { $0.pathExtension.lowercased() == "gba" } } ?? []
        romList = found.sorted { $0.lastPathComponent < $1.lastPathComponent }
        if let first = found.first { load(first) }
    }

    // MARK: - 播放控制

    func togglePlay() { running.toggle() }
    func reset() { core.reset() }

    // MARK: - 输入

    func press(_ key: GBAKey) { pressedKeys.insert(key); applyInput() }
    func release(_ key: GBAKey) { pressedKeys.remove(key); applyInput() }

    private func applyInput() {
        var mask: UInt16 = 0
        for k in pressedKeys { mask |= 1 << k.rawValue }
        core.setInput(GBAInput(rawValue: mask))
    }

    /// 绑定 macOS 键盘到 GBA 按键（方向键 / Z X A S / 回车 / Shift）。
    func installKeyMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            if let key = Self.map(event.keyCode) {
                if event.type == .keyDown { press(key) }
                else { release(key) }
            }
            return event
        }
    }

    func removeKeyMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        self.monitor = nil
        pressedKeys.removeAll()
        applyInput()
    }

    private static func map(_ keyCode: UInt16) -> GBAKey? {
        switch keyCode {
        case 123: return .left
        case 124: return .right
        case 125: return .down
        case 126: return .up
        case 6:  return .a      // z
        case 7:  return .b      // x
        case 0:  return .l      // a
        case 1:  return .r      // s
        case 36: return .start  // return
        case 56, 60: return .select // left/right shift
        default: return nil
        }
    }

    // MARK: - 存档（多槽）

    func saveState(slot: Int? = nil) {
        let s = slot ?? settings.defaultSaveSlot
        let d = core.saveState()
        slotStore.save(d, slot: s)
    }

    func loadSavedState(slot: Int? = nil) {
        let s = slot ?? settings.defaultSaveSlot
        if let d = slotStore.load(s) { _ = core.loadState(d) }
    }

    func savedAt(slot: Int) -> Date? { slotStore.savedAt(slot) }
    func isSlotFilled(_ slot: Int) -> Bool { slotStore.isFilled(slot) }

    // MARK: - 最近游玩 / 收藏

    var recents: [URL] { history.recents }

    func toggleFavorite(_ url: URL) { history.toggleFavorite(url) }
    func isFavorite(_ url: URL) -> Bool { history.isFavorite(url) }
    func removeRecent(_ url: URL) { history.removeRecent(url) }

    // MARK: - 设置

    func saveSettings() { settings.save(to: AppPaths.gbaSettingsFile) }

    // MARK: - 截图

    func captureScreenshot() {
        guard let frame = core.currentFrame() else {
            errorMessage = "当前没有可截图的画面"; return
        }
        guard let png = GBAImage.png(from: frame) else {
            errorMessage = "截图生成失败"; return
        }
        let base = romURL?.deletingPathExtension().lastPathComponent ?? "screen"
        let stamp = ISO8601DateFormatter().string(from: Date())
        let name = "Mango_GBA_\(base)_\(stamp).png"
        let url = AppPaths.gbaScreenshotsDirectory.appendingPathComponent(name)
        do {
            try png.write(to: url)
            lastScreenshot = url
            errorMessage = nil
        } catch {
            errorMessage = "截图保存失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 电池存档

    /// 电池存档落地到 App Support/Mango/gba/saves/<rom>.sav（持久进度）
    private func batteryURL(for url: URL) -> URL {
        AppPaths.gbaSavesDirectory
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".sav")
    }

    func saveBattery() {
        guard let url = romURL else { return }
        try? core.batterySave().write(to: batteryURL(for: url))
    }

    private func loadBatteryIfPresent(for url: URL) {
        let file = batteryURL(for: url)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        if let data = try? Data(contentsOf: file) { core.setBatterySave(data) }
    }
}

/// GBA 模块主视图：未选 ROM 显示选择器，已选则进入运行面板。
struct GBAView: View {
    @StateObject private var model = GBAViewModel()
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            if model.romURL == nil {
                romPicker
            } else {
                emulatorPane
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { model.installKeyMonitor() }
        .onDisappear { model.removeKeyMonitor() }
    }

    // MARK: - ROM 选择器

    private var romPicker: some View {
        VStack(spacing: 16) {
            Image(systemName: "gamecontroller")
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
            Text("GBA 模拟器")
                .font(.headline)
            Text("选择 .gba 文件，或打开一个存放 ROM 的目录。ROM 由你自行提供，本应用不内置任何受版权资源。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 12) {
                Button("打开 ROM 文件…") { model.openROMFile() }
                    .controlSize(.large)
                Button("打开目录…") { model.openROMDirectory() }
                    .controlSize(.large)
            }
            if let err = model.errorMessage {
                Text(err).font(.caption).foregroundStyle(.red)
            }
            if !model.recents.isEmpty {
                recentsList
            }
            if !model.romList.isEmpty {
                Divider().padding(.vertical, 8)
                ScrollView {
                    ForEach(model.romList, id: \.self) { url in
                        Button {
                            model.load(url)
                        } label: {
                            Label(url.lastPathComponent, systemImage: "doc")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(6)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .frame(maxHeight: 200)
            }
        }
        .padding(24)
    }

    private var recentsList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("最近游玩").font(.caption).foregroundStyle(.secondary)
            ScrollView {
                ForEach(model.recents, id: \.self) { url in
                    HStack {
                        Button {
                            model.load(url)
                        } label: {
                            Text(url.lastPathComponent)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        Button {
                            model.toggleFavorite(url)
                        } label: {
                            Image(systemName: model.isFavorite(url) ? "star.fill" : "star")
                        }
                        .buttonStyle(.borderless)
                        Button {
                            model.removeRecent(url)
                        } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(6)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .frame(maxHeight: 160)
        }
        .frame(maxWidth: 420)
    }

    // MARK: - 运行面板

    private var emulatorPane: some View {
        HStack(spacing: 0) {
            // 画面
            GBAMetalView(core: model.core, running: $model.running)
                .aspectRatio(240 / 160, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .padding(12)

            // 右侧控制
            VStack(spacing: 16) {
                if let name = model.romURL?.lastPathComponent {
                    Text(name).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                controlBar
                if let shot = model.lastScreenshot {
                    Text("截图已存：\(shot.lastPathComponent)")
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Divider()
                slotBar
                Divider()
                dpad
                abButtons
                startSelect
                lrButtons
                Spacer()
                Text("键盘：方向键移动，Z=A X=B，A=L S=R，回车=Start，Shift=Select")
                    .font(.caption2).foregroundStyle(.tertiary).multilineTextAlignment(.center)
            }
            .padding(16)
            .frame(width: 260)
        }
    }

    private var controlBar: some View {
        HStack {
            Button(model.running ? "暂停" : "继续") { model.togglePlay() }
            Button("重置") { model.reset() }
            Spacer()
            Button("截图") { model.captureScreenshot() }
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
        }
        .controlSize(.small)
        .sheet(isPresented: $showSettings) {
            GBASettingsView(settings: $model.settings)
        }
    }

    private var slotBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("存档槽").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(0 ..< GBASaveSlotStore.count, id: \.self) { slot in
                    slotColumn(slot)
                }
            }
        }
    }

    private func slotColumn(_ slot: Int) -> some View {
        VStack(spacing: 2) {
            Text("\(slot + 1)").font(.caption2)
            Button("存") { model.saveState(slot: slot) }
                .controlSize(.mini)
            Button("读") { model.loadSavedState(slot: slot) }
                .controlSize(.mini)
                .disabled(!model.isSlotFilled(slot))
        }
        .opacity(model.isSlotFilled(slot) ? 1 : 0.55)
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(model.settings.defaultSaveSlot == slot ? Color.accentColor.opacity(0.18) : Color.clear)
        )
    }

    private var dpad: some View {
        VStack(spacing: 6) {
            holdButton("↑", key: .up)
            HStack(spacing: 6) {
                holdButton("←", key: .left)
                holdButton("↓", key: .down)
                holdButton("→", key: .right)
            }
        }
    }

    private var abButtons: some View {
        HStack(spacing: 16) {
            holdButton("B", key: .b)
            holdButton("A", key: .a)
        }
    }

    private var startSelect: some View {
        HStack(spacing: 16) {
            holdButton("Select", key: .select)
            holdButton("Start", key: .start)
        }
    }

    private var lrButtons: some View {
        HStack(spacing: 16) {
            holdButton("L", key: .l)
            holdButton("R", key: .r)
        }
    }

    /// 按住下发、松开释放的按钮（minimumDuration:0 + pressing 闭包）
    private func holdButton(_ label: String, key: GBAKey) -> some View {
        Text(label)
            .font(.system(.body, design: .rounded).bold())
            .frame(width: 48, height: 40)
            .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
            .onLongPressGesture(minimumDuration: 0, maximumDistance: 1_000_000,
                                pressing: { pressing in
                                    if pressing { model.press(key) } else { model.release(key) }
                                }, perform: {})
    }
}
