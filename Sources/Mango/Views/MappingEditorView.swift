import AppKit
import SwiftUI

/// M3 键位映射编辑器：档案管理 + 绑定列表（点按/滑动）+ 摇杆列表（M3.5）。
/// 取点流程：点「取点」→ 关闭 sheet → 主画布进取点模式 → 点画布回填坐标。
struct MappingEditorView: View {
    @ObservedObject var store: MappingStore
    /// 由 EmulatorView 注入：VM 引用（判断运行中、取 adb 端口）
    let vm: VMProcessManager
    /// 正在编辑的档案（sheet 生命周期内的草稿，改动即时 upsert）
    @State private var draft: MappingProfile?
    /// 录制中的 tap/swipe 绑定下标（nil = 未录制）
    @State private var recordingIndex: Int?
    /// 录制中的摇杆方向键（nil = 未录制）
    @State private var recordingJoystick: (UUID, JoystickDirection)?
    @State private var eventMonitor: Any?
    /// 实时前台包名（编辑器自行轮询 adb；nil=桌面/无应用/未运行）
    @StateObject private var live = LiveForeground()
    /// 前台轮询定时器（仅编辑器打开时运行）
    @State private var liveTimer: DispatchSourceTimer?
    /// 「恢复默认键位」二次确认
    @State private var showingResetConfirm = false

    /// 回调：请求进入 tap 取点模式
    var onRequestPick: ((Int) -> Void)?
    /// 回调：请求进入摇杆中心点取点模式
    var onRequestJoystickPick: ((UUID) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if store.profiles.isEmpty {
                emptyState
            } else {
                ScrollView {
                    packageSection
                    Divider().padding(.vertical, 6)
                    bindingSection
                    Divider().padding(.vertical, 6)
                    joystickSection
                }
                Divider()
                footer
            }
        }
        .frame(width: 480, height: 460)
        .onAppear {
            if draft == nil { draft = store.profiles.first }
            startLiveWatcher()
        }
        .onDisappear { stopRecording(); stopLiveWatcher() }
    }

    private var header: some View {
        HStack {
            Text("键位映射")
                .font(.headline)
            Spacer()
            Toggle("映射总开关", isOn: $store.mappingEnabled)
                .toggleStyle(.switch)
                .controlSize(.small)
            Button {
                let profile = MappingProfile(name: "档案 \(store.profiles.count + 1)")
                store.upsertProfile(profile)
                draft = profile
            } label: {
                Image(systemName: "plus")
            }
            .help("新建档案")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            ContentUnavailableView {
                Label("还没有映射档案", systemImage: "keyboard")
            } description: {
                Text("点右上角 + 新建档案，然后为按键绑定屏幕位置或摇杆。")
            }
            Spacer()
        }
    }

    // MARK: - 应用绑定（按应用自动切换，零包名手填）

    @ViewBuilder
    private var packageSection: some View {
        if let draft {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("当前档案：\(draft.name)").font(.subheadline.bold())
                    Spacer()
                    if store.activeProfileID == draft.id {
                        Label("当前生效", systemImage: "checkmark.circle.fill")
                            .font(.caption).foregroundStyle(.green)
                    }
                }
                statusLine(draft)

                if vm.status == .running {
                    // 实时前台应用 + 一键绑定
                    HStack(spacing: 6) {
                        Image(systemName: "app.fill").foregroundStyle(.secondary)
                        Text("当前前台应用：").foregroundStyle(.secondary)
                        if let pkg = live.package {
                            Text(pkg)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.blue)
                                .textSelection(.enabled)
                        } else {
                            Text("桌面 / 无应用").foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)

                    if let pkg = live.package {
                        Button {
                            bindTo(pkg)
                        } label: {
                            Label("绑定到这个应用", systemImage: "link")
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    } else {
                        Text("在游戏里打开后，这里会显示它的名字，点「绑定到这个应用」即可（无需手填包名）。")
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Label("先启动虚拟机、在目标游戏里打开，再回来点「绑定到这个应用」。",
                          systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 已绑定时的管理
                if let bound = draft.packageBound {
                    HStack(spacing: 8) {
                        Label("已绑定", systemImage: "link")
                            .font(.caption).foregroundStyle(.green)
                        Text(bound)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        if vm.status == .running {
                            Button("改绑当前应用") {
                                if let p = live.package { bindTo(p) }
                            }
                            .controlSize(.small)
                        }
                        Button("解绑", role: .destructive) { bindTo(nil) }
                            .controlSize(.small)
                    }
                }

                DisclosureGroup("高级：手动输入包名") {
                    TextField("如 com.miHoYo.GenshinImpact", text: packageBinding())
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                }
                .font(.caption)
            }
            .padding(.horizontal, 14)
        }
    }

    private func bindTo(_ pkg: String?) {
        guard var p = draft else { return }
        p.packageBound = pkg
        draft = p
        store.upsertProfile(p)
    }

    @ViewBuilder
    private func statusLine(_ p: MappingProfile) -> some View {
        if let bound = p.packageBound {
            Label("仅在「\(bound)」前台时启用本档案（含摇杆）。", systemImage: "app")
                .font(.caption).foregroundStyle(.green)
                .fixedSize(horizontal: false, vertical: true)
        } else if store.globalDefaultProfileID == p.id {
            Label("全局默认：所有应用都走这个档案。想只在游戏里用摇杆？给「游戏摇杆（WASD）」绑定应用即可。",
                  systemImage: "globe")
                .font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Label("未绑定：本档案不会自动启用，请点上方「绑定到这个应用」。",
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func packageBinding() -> SwiftUI.Binding<String> {
        SwiftUI.Binding(
            get: { draft?.packageBound ?? "" },
            set: { newValue in
                guard var p = draft else { return }
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                p.packageBound = trimmed.isEmpty ? nil : trimmed
                draft = p
                store.upsertProfile(p)
            })
    }

    // MARK: - 点按 / 滑动绑定

    @ViewBuilder
    private var bindingSection: some View {
        if let draft {
            VStack(alignment: .leading, spacing: 4) {
                Text("按键绑定").font(.subheadline.bold())
                if draft.bindings.isEmpty {
                    Text("暂无，点下方「添加绑定」新增。").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(draft.bindings.indices, id: \.self) { idx in
                    bindingRow(idx)
                }
            }
            .padding(.horizontal, 14)
        }
    }

    @ViewBuilder
    private func bindingRow(_ idx: Int) -> some View {
        if let draft, idx < draft.bindings.count {
            let binding = draft.bindings[idx]
            HStack(spacing: 8) {
                Text(keyLabel(binding.source))
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 80, alignment: .leading)
                Text(targetLabel(binding.target))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if recordingIndex == idx {
                    Text("按任意键…").foregroundStyle(.orange).font(.callout)
                } else {
                    Button("改键") { startRecording(index: idx) }.controlSize(.small)
                }
                if case .tap = binding.target {
                    Button("取点") { onRequestPick?(idx) }.controlSize(.small)
                }
                Button {
                    var updated = draft
                    updated.bindings.remove(at: idx)
                    self.draft = updated
                    store.upsertProfile(updated)
                } label: {
                    Image(systemName: "trash")
                }
                .controlSize(.small)
                .foregroundStyle(.red)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - 摇杆

    @ViewBuilder
    private var joystickSection: some View {
        if let draft {
            VStack(alignment: .leading, spacing: 6) {
                Text("虚拟摇杆（WASD 连续偏移）").font(.subheadline.bold())
                // 第一次用必看：中心点不取，WASD 会推到屏幕左下角而非游戏摇杆
                Label("第一次用：点右侧「取点」，把中心点放到你游戏里的虚拟摇杆上，之后按 W/A/S/D 才能推对位置。",
                      systemImage: "lightbulb")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if draft.joystickBindings.isEmpty {
                    Text("暂无，点下方「添加摇杆」新增；中心点取点后按 WASD 即可推动。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(draft.joystickBindings) { jb in
                    joystickRow(jb)
                }
            }
            .padding(.horizontal, 14)
        }
    }

    @ViewBuilder
    private func joystickRow(_ jb: JoystickBinding) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(jb.name).font(.callout.bold())
                Spacer()
                Button("取点") { onRequestJoystickPick?(jb.id) }.controlSize(.small)
                Button {
                    guard var p = draft else { return }
                    p.joystickBindings.removeAll { $0.id == jb.id }
                    draft = p
                    store.upsertProfile(p)
                } label: { Image(systemName: "trash") }
                .controlSize(.small)
                .foregroundStyle(.red)
            }
            HStack {
                Text("中心 \(Int(jb.cx * 100))%, \(Int(jb.cy * 100))%")
                Spacer()
                Text("半径 \(Int(jb.radius * 100))%").foregroundStyle(.secondary)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            Slider(value: radiusBinding(for: jb.id), in: 0.04...0.3)
                .controlSize(.small)
            HStack(spacing: 6) {
                ForEach(JoystickDirection.allCases, id: \.self) { dir in
                    directionSlot(jb: jb, dir: dir)
                }
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private func directionSlot(jb: JoystickBinding, dir: JoystickDirection) -> some View {
        let code = jb.assignments[dir]
        let isRecording = recordingJoystick?.0 == jb.id && recordingJoystick?.1 == dir
        return Button {
            startRecordingJoystick(id: jb.id, direction: dir)
        } label: {
            VStack(spacing: 2) {
                Text(dirLabel(dir)).font(.caption2)
                Text(isRecording ? "按任意键…" : (code != nil ? KeyNames.label(for: code!) : "—"))
                    .font(.system(.caption, design: .monospaced))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(isRecording ? Color.orange.opacity(0.3) : Color.secondary.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private func radiusBinding(for id: UUID) -> SwiftUI.Binding<Double> {
        SwiftUI.Binding(get: {
            draft?.joystickBindings.first(where: { $0.id == id })?.radius ?? 0.12
        }, set: { newValue in
            guard var p = draft else { return }
            if let idx = p.joystickBindings.firstIndex(where: { $0.id == id }) {
                p.joystickBindings[idx].radius = newValue
                draft = p
                store.upsertProfile(p)
            }
        })
    }

    private var footer: some View {
        HStack {
            Button {
                guard let draft else { return }
                var updated = draft
                updated.bindings.append(Binding(source: .keyCode(0), target: .tap(x: 0.5, y: 0.5)))
                self.draft = updated
                store.upsertProfile(updated)
                startRecording(index: updated.bindings.count - 1)
            } label: { Label("添加绑定", systemImage: "plus.circle") }
            Button {
                guard let draft else { return }
                var updated = draft
                var jb = JoystickBinding(name: "摇杆 \(updated.joystickBindings.count + 1)")
                jb.assignments = JoystickBinding.wasdPreset
                updated.joystickBindings.append(jb)
                self.draft = updated
                store.upsertProfile(updated)
            } label: { Label("添加摇杆", systemImage: "gamecontroller") }
            Spacer()
            Button("恢复默认键位", role: .destructive) {
                showingResetConfirm = true
            }
            .controlSize(.small)
            if let draft {
                Button("删除档案", role: .destructive) {
                    store.deleteProfile(id: draft.id)
                    self.draft = store.profiles.first
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .alert("恢复默认键位？", isPresented: $showingResetConfirm) {
            Button("恢复", role: .destructive) {
                store.resetToDefaults()
                draft = store.profiles.first
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清空你所有的映射档案，恢复为初始的「日常（无摇杆）」+「游戏摇杆（WASD）」。此操作不可撤销。")
        }
    }

    // MARK: - 按键录制

    private func startRecording(index: Int) {
        stopRecording()
        recordingIndex = index
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let idx = self.recordingIndex, let draft = self.draft,
                  idx < draft.bindings.count else { return event }
            var updated = draft
            updated.bindings[idx].source = .keyCode(Int(event.keyCode))
            self.draft = updated
            self.store.upsertProfile(updated)
            self.recordingIndex = nil
            DispatchQueue.main.async { self.stopRecording() }
            return nil
        }
        eventMonitor = monitor
    }

    private func startRecordingJoystick(id: UUID, direction: JoystickDirection) {
        stopRecording()
        recordingJoystick = (id, direction)
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let (jid, dir) = self.recordingJoystick,
                  var p = self.draft,
                  let jidx = p.joystickBindings.firstIndex(where: { $0.id == jid }) else { return event }
            let code = Int(event.keyCode)
            // 同键不能占两个方向：从其它方向清除
            for other in JoystickDirection.allCases where other != dir {
                if p.joystickBindings[jidx].assignments[other] == code {
                    p.joystickBindings[jidx].assignments[other] = nil
                }
            }
            p.joystickBindings[jidx].assignments[dir] = code
            self.draft = p
            self.store.upsertProfile(p)
            self.recordingJoystick = nil
            DispatchQueue.main.async { self.stopRecording() }
            return nil
        }
        eventMonitor = monitor
    }

    private func stopRecording() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        eventMonitor = nil
        recordingIndex = nil
        recordingJoystick = nil
    }

    // MARK: - 实时前台包名轮询（供一键绑定，零手填）

    private func startLiveWatcher() {
        guard liveTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 1.0, repeating: 1.5)
        timer.setEventHandler { [weak vm, weak live] in
            guard let vm, let live, vm.status == .running, vm.adbHostPort != 0 else { return }
            let port = vm.adbHostPort
            DispatchQueue.global(qos: .utility).async {
                _ = AdbChannel.connect(port: port)
                let pkg: String? = switch AdbChannel.foregroundPackage(port: port) {
                case .success(let p): p
                case .failure: nil
                }
                DispatchQueue.main.async { live.package = pkg }
            }
        }
        timer.resume()
        liveTimer = timer
    }

    private func stopLiveWatcher() {
        liveTimer?.cancel()
        liveTimer = nil
    }

    // MARK: - 标签

    private func keyLabel(_ source: InputSource) -> String {
        if case .keyCode(let code) = source { return KeyNames.label(for: code) }
        return "未知"
    }

    private func targetLabel(_ target: TouchTarget) -> String {
        switch target {
        case .tap(let x, let y):
            return "点击 \(Int(x * 100))%, \(Int(y * 100))%"
        case .swipe(let x1, let y1, let x2, let y2, let d):
            return "滑动 \(Int(x1*100)),\(Int(y1*100))→\(Int(x2*100)),\(Int(y2*100)) \(d)ms"
        case .androidKey(let k):
            return "Android 键 \(k)"
        }
    }

    private func dirLabel(_ dir: JoystickDirection) -> String {
        switch dir {
        case .up: return "上"
        case .down: return "下"
        case .left: return "左"
        case .right: return "右"
        }
    }
}

/// 编辑器内实时前台包名持有者（引用类型，便于定时器跨上下文更新 @Published）。
@MainActor
private final class LiveForeground: ObservableObject {
    @Published var package: String?
}
