import AppKit
import SwiftUI

/// M3 键位映射编辑器：档案管理 + 绑定列表（点按/滑动）+ 摇杆列表（M3.5）。
/// 取点流程：点「取点」→ 关闭 sheet → 主画布进取点模式 → 点画布回填坐标。
struct MappingEditorView: View {
    @ObservedObject var store: MappingStore
    /// 正在编辑的档案（sheet 生命周期内的草稿，改动即时 upsert）
    @State private var draft: MappingProfile?
    /// 录制中的 tap/swipe 绑定下标（nil = 未录制）
    @State private var recordingIndex: Int?
    /// 录制中的摇杆方向键（nil = 未录制）
    @State private var recordingJoystick: (UUID, JoystickDirection)?
    @State private var eventMonitor: Any?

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
        }
        .onDisappear { stopRecording() }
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

    // MARK: - 应用绑定（按应用自动切换）

    @ViewBuilder
    private var packageSection: some View {
        if let draft {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("当前档案：\(draft.name)").font(.subheadline.bold())
                    Spacer()
                    if store.activeProfileID == draft.id {
                        Label("当前生效", systemImage: "checkmark.circle.fill")
                            .font(.caption).foregroundStyle(.green)
                    }
                }
                TextField("绑定包名（可选），如 com.miHoYo.GenshinImpact",
                          text: packageBinding())
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                Text("留空 = 全局默认（任何未绑定应用都走它）；填写后仅当该应用在前台时才自动启用本档案。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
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
